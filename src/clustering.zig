//! Chinese Whispers clustering, ported from
//! [dlib](https://dlib.net/dlib/clustering/chinese_whispers.h.html).

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Io = std.Io;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectError = std.testing.expectError;

const parallel = @import("parallel.zig");

pub const Error = error{
    OutOfMemory,
    /// `threshold` is negative or not finite.
    InvalidThreshold,
    /// `labels` does not have one entry per embedding.
    LabelCountMismatch,
    /// The embeddings are not all the same length.
    DimensionMismatch,
};

/// Inputs to `chineseWhispers`. `threshold` has no default because the right value depends on the
/// embedding space; the tuning knobs default to dlib's.
pub const Options = struct {
    /// Two embeddings are connected when their Euclidean distance is below this.
    threshold: f64,
    /// Passes over the graph. Each pass updates as many randomly chosen nodes as there are nodes.
    iterations: u32 = 100,
    /// Seed for the node visit order.
    seed: u64 = 0,
};

/// Clusters `embeddings` by connecting every pair with Euclidean distance strictly less than
/// `options.threshold` and propagating labels over that graph. Returns the number of clusters;
/// ids are contiguous from 0, and an embedding with no neighbour within the threshold ends up
/// alone in its own cluster.
///
/// The O(n^2 * dim) pairwise pass runs in row bands on `io` and allocates per band, so
/// `allocator` must be thread-safe; propagation is sequential.
pub fn chineseWhispers(
    comptime T: type,
    io: Io,
    allocator: Allocator,
    /// One slice per embedding; all must be the same length.
    embeddings: []const []const T,
    /// Receives one cluster id per embedding.
    labels: []u32,
    options: Options,
) Error!u32 {
    comptime assert(@typeInfo(T) == .float);
    if (!std.math.isFinite(options.threshold) or options.threshold < 0) return error.InvalidThreshold;
    if (labels.len != embeddings.len) return error.LabelCountMismatch;
    const n: u32 = @intCast(embeddings.len);
    if (n == 0) return 0;
    for (embeddings[1..]) |row| {
        if (row.len != embeddings[0].len) return error.DimensionMismatch;
    }

    const neighbors = try findNeighbors(T, io, allocator, embeddings, options.threshold);
    defer {
        for (neighbors) |*list| list.deinit(allocator);
        allocator.free(neighbors);
    }

    // Compressed sparse row adjacency, each pair stored in both directions. Degrees are counted
    // two slots ahead so that `offsets[i + 1]` doubles as node i's fill cursor: once it has
    // advanced to the end of node i, its neighbours are `targets[offsets[i]..offsets[i + 1]]`.
    const offsets = try allocator.alloc(usize, n + 2);
    defer allocator.free(offsets);
    @memset(offsets, 0);
    for (neighbors) |band| for (band.items) |pair| {
        offsets[pair.a + 2] += 1;
        offsets[pair.b + 2] += 1;
    };
    for (1..offsets.len) |i| offsets[i] += offsets[i - 1];

    const targets = try allocator.alloc(u32, offsets[n + 1]);
    defer allocator.free(targets);
    for (neighbors) |band| for (band.items) |pair| {
        targets[offsets[pair.a + 1]] = pair.b;
        targets[offsets[pair.b + 1]] = pair.a;
        offsets[pair.a + 1] += 1;
        offsets[pair.b + 1] += 1;
    };

    for (labels, 0..) |*label, i| label.* = @intCast(i);

    // `touched` keeps the reset O(degree) rather than O(n).
    const tally = try allocator.alloc(u32, n);
    defer allocator.free(tally);
    @memset(tally, 0);
    const touched = try allocator.alloc(u32, n);
    defer allocator.free(touched);

    var prng: std.Random.DefaultPrng = .init(options.seed);
    const rand = prng.random();
    // u64 count: `n * iterations` can exceed a 32-bit usize.
    var steps = @as(u64, n) * options.iterations;
    while (steps > 0) : (steps -= 1) {
        const idx = rand.uintLessThan(u32, n);

        var num_touched: u32 = 0;
        for (targets[offsets[idx]..offsets[idx + 1]]) |target| {
            const label = labels[target];
            if (tally[label] == 0) {
                touched[num_touched] = label;
                num_touched += 1;
            }
            tally[label] += 1;
        }

        // Ties go to the smaller label id, the order dlib's std::map scan settles them in.
        var best_label = labels[idx];
        var best_count: u32 = 0;
        for (touched[0..num_touched]) |label| {
            if (tally[label] > best_count or (tally[label] == best_count and label < best_label)) {
                best_count = tally[label];
                best_label = label;
            }
            tally[label] = 0;
        }
        labels[idx] = best_label;
    }

    // `tally` is all zeros again; reuse it to renumber the labels by first appearance.
    var num_clusters: u32 = 0;
    for (labels) |*label| {
        if (tally[label.*] == 0) {
            num_clusters += 1;
            tally[label.*] = num_clusters;
        }
        label.* = tally[label.*] - 1;
    }
    return num_clusters;
}

const Pair = struct { a: u32, b: u32 };

/// Rows compared together against each `j`, so that `j` is read from memory once per tile rather
/// than once per row: the pairwise pass is bandwidth-bound once the embeddings outgrow the cache.
const tile_rows = 32;

/// Every pair of embeddings closer than `threshold`. The total is not known ahead of time, so each
/// band grows its own list.
fn findNeighbors(
    comptime T: type,
    io: Io,
    allocator: Allocator,
    embeddings: []const []const T,
    threshold: f64,
) ![]ArrayList(Pair) {
    const n = embeddings.len;
    const tiles = (n + tile_rows - 1) / tile_rows;
    // Tile t costs about n - t * tile_rows, so even bands would leave band 0 with a quarter of the
    // work. Pairing tile t with tile tiles-1-t makes every band cost the same.
    const half = (tiles + 1) / 2;
    const bands = parallel.bandCount(half, tile_rows * n * embeddings[0].len);
    const lists = try allocator.alloc(ArrayList(Pair), bands);
    @memset(lists, .empty);
    errdefer {
        for (lists) |*list| list.deinit(allocator);
        allocator.free(lists);
    }

    const Ctx = struct {
        embeddings: []const []const T,
        lists: []ArrayList(Pair),
        allocator: Allocator,
        limit: f64,
        tiles: usize,

        fn band(c: @This(), index: usize, tile_start: usize, tile_end: usize) !void {
            const list = &c.lists[index];
            for (tile_start..tile_end) |t| {
                try c.scanTile(list, t);
                const mirror = c.tiles - 1 - t;
                if (mirror > t) try c.scanTile(list, mirror);
            }
        }

        fn scanTile(c: @This(), list: *ArrayList(Pair), t: usize) !void {
            const first = t * tile_rows;
            const last = @min(first + tile_rows, c.embeddings.len);
            for (first + 1..c.embeddings.len) |j| {
                const b = c.embeddings[j];
                for (first..@min(last, j)) |i| {
                    if (withinDistance(T, c.embeddings[i], b, c.limit)) {
                        try list.append(c.allocator, .{ .a = @intCast(i), .b = @intCast(j) });
                    }
                }
            }
        }
    };
    const ctx: Ctx = .{ .embeddings = embeddings, .lists = lists, .allocator = allocator, .limit = threshold * threshold, .tiles = tiles };
    try parallel.forRowBandsTry(io, half, bands, ctx, Ctx.band);

    return lists;
}

/// Whether the squared Euclidean distance between `a` and `b` is strictly less than `limit`.
/// Every term is non-negative, so once the running sum passes `limit` the answer is settled and
/// the scan bails out; the result matches summing all dimensions. The sum is checked after 16
/// elements, then after a block that doubles each time: a far pair is rejected almost at once,
/// while a close pair in a wide embedding is not slowed by a horizontal reduce every 16 elements.
/// Each block accumulates in `T` across four independent vectors (a single chain is latency-bound)
/// and widens to f64 once.
fn withinDistance(comptime T: type, a: []const T, b: []const T, limit: f64) bool {
    const lanes = std.simd.suggestVectorLength(T) orelse 1;
    const V = @Vector(lanes, T);
    var sum: f64 = 0;
    var i: usize = 0;
    var block: usize = @max(16, lanes);
    while (i < a.len) {
        const end = @min(i + block, a.len);
        var acc: [4]V = @splat(@splat(0));
        while (i + 4 * lanes <= end) : (i += 4 * lanes) {
            inline for (0..4) |k| {
                const av: V = a[i + k * lanes ..][0..lanes].*;
                const bv: V = b[i + k * lanes ..][0..lanes].*;
                const d = av - bv;
                acc[k] += d * d;
            }
        }
        while (i + lanes <= end) : (i += lanes) {
            const av: V = a[i..][0..lanes].*;
            const bv: V = b[i..][0..lanes].*;
            const d = av - bv;
            acc[0] += d * d;
        }
        var partial: T = @reduce(.Add, (acc[0] + acc[1]) + (acc[2] + acc[3]));
        for (a[i..end], b[i..end]) |x, y| {
            const d = x - y;
            partial += d * d;
        }
        sum += partial;
        i = end;
        if (sum >= limit) return false;
        block *= 2;
    }
    return sum < limit;
}

// ---- Tests ----

/// Two well-separated blobs of three points each, in the plane.
const blobs: []const []const f64 = &.{
    &.{ 0.0, 0.0 }, &.{ 0.1, 0.2 }, &.{ 0.2, 0.0 },
    &.{ 9.0, 9.0 }, &.{ 9.1, 9.2 }, &.{ 9.2, 9.0 },
};

fn cluster(embeddings: []const []const f64, threshold: f64, labels: []u32) !u32 {
    return chineseWhispers(f64, parallel.inline_io, std.testing.allocator, embeddings, labels, .{ .threshold = threshold });
}

test "chineseWhispers: separates two blobs" {
    var labels: [6]u32 = undefined;
    try expectEqual(2, try cluster(blobs, 1.0, &labels));
    try expectEqualSlices(u32, &.{ 0, 0, 0, 1, 1, 1 }, &labels);
}

test "chineseWhispers: leaves lone embeddings in their own cluster" {
    var labels: [6]u32 = undefined;
    try expectEqual(6, try cluster(blobs, 0.01, &labels));
    try expectEqualSlices(u32, &.{ 0, 1, 2, 3, 4, 5 }, &labels);

    const outlier: []const []const f64 = &.{ &.{ 0.0, 0.0 }, &.{ 0.1, 0.1 }, &.{ 50.0, 50.0 } };
    var three: [3]u32 = undefined;
    try expectEqual(2, try cluster(outlier, 1.0, &three));
    try expectEqualSlices(u32, &.{ 0, 0, 1 }, &three);
}

test "chineseWhispers: merges everything above the largest distance" {
    var labels: [6]u32 = undefined;
    try expectEqual(1, try cluster(blobs, 100.0, &labels));
    try expectEqualSlices(u32, &.{ 0, 0, 0, 0, 0, 0 }, &labels);
}

test "chineseWhispers: handles the empty and single-embedding cases" {
    var none: [0]u32 = undefined;
    try expectEqual(0, try cluster(&.{}, 1.0, &none));

    var one: [1]u32 = undefined;
    try expectEqual(1, try cluster(&.{&.{ 1.0, 2.0 }}, 1.0, &one));
    try expectEqual(0, one[0]);
}

test "chineseWhispers: rejects malformed input" {
    var labels: [6]u32 = undefined;
    try expectError(error.InvalidThreshold, cluster(blobs, -1, &labels));
    try expectError(error.InvalidThreshold, cluster(blobs, std.math.inf(f64), &labels));

    var wrong: [3]u32 = undefined;
    try expectError(error.LabelCountMismatch, cluster(blobs, 1.0, &wrong));

    const ragged: []const []const f64 = &.{ &.{ 0.0, 1.0 }, &.{2.0} };
    var two: [2]u32 = undefined;
    try expectError(error.DimensionMismatch, cluster(ragged, 1.0, &two));
}

test "chineseWhispers: connects strictly closer than threshold" {
    // Distance between (0, 0) and (1, 0) is exactly 1.0.
    const pair: []const []const f64 = &.{ &.{ 0.0, 0.0 }, &.{ 1.0, 0.0 } };
    var labels: [2]u32 = undefined;

    // At threshold = 1.0, distance is not strictly less, so nodes stay in separate clusters.
    try expectEqual(2, try cluster(pair, 1.0, &labels));
    try expectEqualSlices(u32, &.{ 0, 1 }, &labels);

    // At threshold = 1.001, distance < threshold, so they merge.
    try expectEqual(1, try cluster(pair, 1.001, &labels));
    try expectEqualSlices(u32, &.{ 0, 0 }, &labels);
}

test "chineseWhispers: supports f16 embeddings" {
    const p1 = [_]f16{ 0.0, 0.0 };
    const p2 = [_]f16{ 0.1, 0.1 };
    const embs: []const []const f16 = &.{ &p1, &p2 };
    var labels: [2]u32 = undefined;
    const k = try chineseWhispers(f16, parallel.inline_io, std.testing.allocator, embs, &labels, .{ .threshold = 1.0 });
    try expectEqual(1, k);
    try expectEqualSlices(u32, &.{ 0, 0 }, &labels);
}

test "chineseWhispers: clusters f32 embeddings of realistic width" {
    const allocator = std.testing.allocator;
    const dim = 128;
    const per_cluster = 40;
    const planted = 4;

    var prng: std.Random.DefaultPrng = .init(0xE1BE);
    const rand = prng.random();
    const storage = try allocator.alloc([dim]f32, planted * per_cluster);
    defer allocator.free(storage);
    const embeddings = try allocator.alloc([]const f32, storage.len);
    defer allocator.free(embeddings);
    for (storage, embeddings, 0..) |*point, *row, i| {
        const center: f32 = @floatFromInt((i / per_cluster) * 10);
        for (point) |*v| v.* = center + (rand.float(f32) - 0.5) * 0.01;
        row.* = point;
    }

    const labels = try allocator.alloc(u32, embeddings.len);
    defer allocator.free(labels);

    var threaded: Io.Threaded = .init(allocator, .{ .async_limit = .limited(8) });
    defer threaded.deinit();

    try expectEqual(planted, try chineseWhispers(f32, threaded.io(), allocator, embeddings, labels, .{ .threshold = 1.0 }));
    for (labels, 0..) |label, i| try expectEqual(i / per_cluster, label);

    const serial = try allocator.alloc(u32, embeddings.len);
    defer allocator.free(serial);
    _ = try chineseWhispers(f32, parallel.inline_io, allocator, embeddings, serial, .{ .threshold = 1.0 });
    try expectEqualSlices(u32, labels, serial);
}
