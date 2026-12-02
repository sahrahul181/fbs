const std = @import("std");
const rt = @import("fbs_rt");
const fbs = @import("stress_fbs");

fn buildLargePayload(gpa: std.mem.Allocator, count: usize, force_defaults: bool) ![]u8 {
    var b = try rt.Builder.init(gpa, 0); // start at 0 cap to force full growth path
    defer b.deinit();
    b.force_defaults = force_defaults;

    const empty_off = try fbs.Empty.create(&b, .{});
    const kw_label = try b.createString("kw-ok");
    const kw_off = try fbs.KeywordAndDeprecated.create(&b, .{
        .type = 7,
        .@"align" = true,
        .label = kw_label,
        .@"error" = 99,
    });

    // Build a 20-deep TreeNode chain + wide children on the root node.
    var chain_off: rt.Offset = 0;
    for (0..20) |depth| {
        var name_buf: [32]u8 = undefined;
        const label = try std.fmt.bufPrint(&name_buf, "node-{d}", .{depth});
        const label_off = try b.createString(label);
        chain_off = try fbs.TreeNode.create(&b, .{
            .label = label_off,
            .weight = @as(f64, @floatFromInt(depth)) + 0.5,
            .next = chain_off,
        });
    }

    var item_types = try gpa.alloc(fbs.PayloadType, count);
    defer gpa.free(item_types);
    var item_vals = try gpa.alloc(rt.Offset, count);
    defer gpa.free(item_vals);

    var metrics_packs = try gpa.alloc(fbs.Envelope.Pack, count);
    defer gpa.free(metrics_packs);
    var signed_vals = try gpa.alloc(fbs.SignedMode, count);
    defer gpa.free(signed_vals);

    for (0..count) |i| {
        const idx_u64: u64 = @intCast(i);
        metrics_packs[i] = .{
            .head = .{
                .flag = @truncate(i),
                .big = idx_u64 * 1_000_003 + 17,
                .ratio = @as(f64, @floatFromInt(i)) * 0.125,
                .small = @intCast(@as(i32, @intCast(i % 1000)) - 500),
            },
            .count = @intCast(i * 3),
        };
        signed_vals[i] = switch (i % 3) {
            0 => .Neg,
            1 => .Zero,
            else => .Pos,
        };

        switch (i % 3) {
            0 => {
                var tag_buf: [32]u8 = undefined;
                const t0 = try b.createString(try std.fmt.bufPrint(&tag_buf, "t-{d}", .{i}));
                const t1 = try b.createString("common");
                const tags = try b.createOffsetVector(&.{ t0, t1 });
                const raw = try b.createBytes(&.{ @truncate(i), @truncate(i >> 8), 0xAA });
                item_types[i] = .Leaf;
                item_vals[i] = try fbs.Leaf.create(&b, .{
                    .id = idx_u64,
                    .metrics = metrics_packs[i],
                    .tags = tags,
                    .bytes = raw,
                    .mode = signed_vals[i],
                });
            },
            1 => {
                const lbl = try b.createString("inline-node");
                item_types[i] = .TreeNode;
                item_vals[i] = try fbs.TreeNode.create(&b, .{
                    .label = lbl,
                    .weight = 42.25,
                });
            },
            else => {
                item_types[i] = .Empty;
                item_vals[i] = try fbs.Empty.create(&b, .{});
            },
        }
    }

    const items_type_off = try b.createScalarVector(fbs.PayloadType, item_types);
    const items_val_off = try b.createOffsetVector(item_vals);
    const metrics_vec_off = try b.createStructVector(fbs.Envelope.Pack, metrics_packs);
    const signed_vec_off = try b.createScalarVector(fbs.SignedMode, signed_vals);

    const root_off = try fbs.StressRoot.create(&b, .{
        .seq = 0xDEADBEEF_CAFEBABE,
        .empty = empty_off,
        .kw = kw_off,
        .tree = chain_off,
        .items_type = items_type_off,
        .items = items_val_off,
        .metrics_vec = metrics_vec_off,
        .signed_vec = signed_vec_off,
    });
    try b.finish(root_off, fbs.file_identifier);

    // Ensure vtable deduplication kept vtable count tiny relative to thousands of tables.
    try std.testing.expect(b.vtables.items.len <= 10);

    return gpa.dupe(u8, b.finishedBytes());
}

test "stress: large payload (1500 union items, struct alignment, vtable dedup)" {
    const gpa = std.testing.allocator;
    const n: usize = 1500;
    const bytes = try buildLargePayload(gpa, n, false);
    defer gpa.free(bytes);

    const root = try fbs.StressRoot.fromBytesVerified(bytes);
    try std.testing.expectEqual(@as(u64, 0xDEADBEEF_CAFEBABE), root.seq());

    const kw = root.kw().?;
    try std.testing.expectEqual(@as(i32, 7), kw.type());
    try std.testing.expect(kw.@"align"());
    try std.testing.expectEqual(@as(u64, 99), kw.@"error"());
    try std.testing.expectEqualStrings("kw-ok", kw.label().?);

    // Walk the 20-deep TreeNode chain.
    var cur = root.tree();
    var depth_seen: usize = 0;
    while (cur) |node| : (cur = node.next()) {
        depth_seen += 1;
    }
    try std.testing.expectEqual(@as(usize, 20), depth_seen);

    const items = root.items().?;
    try std.testing.expectEqual(n, items.len);
    const mvec = root.metrics_vec().?;
    try std.testing.expectEqual(n, mvec.len);
    const svec = root.signed_vec().?;
    try std.testing.expectEqual(n, svec.len);

    for (0..n) |i| {
        const m = mvec.at(i);
        try std.testing.expectEqual(@as(u8, @truncate(i)), m.head().flag());
        try std.testing.expectEqual(@as(u64, @as(u64, @intCast(i)) * 1_000_003 + 17), m.head().big());
        try std.testing.expectApproxEqAbs(@as(f64, @floatFromInt(i)) * 0.125, m.head().ratio(), 1e-12);
        try std.testing.expectEqual(@as(i16, @intCast(@as(i32, @intCast(i % 1000)) - 500)), m.head().small());
        try std.testing.expectEqual(@as(u32, @intCast(i * 3)), m.count());

        switch (items.at(i).?) {
            .Leaf => |leaf| {
                try std.testing.expectEqual(@as(u64, @intCast(i)), leaf.id());
                try std.testing.expectEqual(svec.at(i), leaf.mode());
                try std.testing.expectEqualStrings("common", leaf.tags().?.at(1));
                try std.testing.expectEqual(@as(u8, 0xAA), leaf.bytes().?[2]);
            },
            .TreeNode => |node| {
                try std.testing.expectEqualStrings("inline-node", node.label().?);
                try std.testing.expectApproxEqAbs(@as(f64, 42.25), node.weight(), 1e-12);
            },
            .Empty => {},
        }
    }
}

test "stress: builder reset reuse and force_defaults" {
    const gpa = std.testing.allocator;
    var b = try rt.Builder.init(gpa, 64);
    defer b.deinit();

    for (0..300) |iter| {
        b.reset();
        b.force_defaults = (iter % 2 == 1);

        const lbl = try b.createString("iter-leaf");
        const kw = try fbs.KeywordAndDeprecated.create(&b, .{
            .label = lbl,
        });
        const root_off = try fbs.StressRoot.create(&b, .{
            .seq = @intCast(iter),
            .kw = kw,
        });
        try b.finish(root_off, fbs.file_identifier);

        const bytes = b.finishedBytes();
        const root = try fbs.StressRoot.fromBytesVerified(bytes);
        try std.testing.expectEqual(@as(u64, @intCast(iter)), root.seq());
        try std.testing.expectEqual(@as(i32, 7), root.kw().?.type());
        try std.testing.expectEqual(@as(u64, 99), root.kw().?.@"error"());
    }
}

test "stress: size-prefixed buffers" {
    const gpa = std.testing.allocator;
    var b = try rt.Builder.init(gpa, 64);
    defer b.deinit();

    const lbl = try b.createString("sized");
    const node_off = try fbs.TreeNode.create(&b, .{ .label = lbl, .weight = 3.5 });
    try b.finishSizePrefixed(node_off, null);

    const framed = b.finishedBytes();
    const declared_len = rt.readScalar(rt.UOffset, framed, 0);
    try std.testing.expectEqual(@as(usize, framed.len - 4), declared_len);

    const payload = framed[4..];
    const node = try fbs.TreeNode.fromBytesVerified(payload);
    try std.testing.expectEqualStrings("sized", node.label().?);
    try std.testing.expectApproxEqAbs(@as(f64, 3.5), node.weight(), 1e-12);
}

test "stress: recursion depth and max_tables limits" {
    const gpa = std.testing.allocator;
    var b = try rt.Builder.init(gpa, 256);
    defer b.deinit();

    // Build a chain of 70 TreeNodes (exceeds default max_depth = 64).
    var cur: rt.Offset = 0;
    for (0..70) |_| {
        const lbl = try b.createString("n");
        cur = try fbs.TreeNode.create(&b, .{ .label = lbl, .next = cur });
    }
    try b.finish(cur, null);
    const bytes = b.finishedBytes();

    try std.testing.expectError(error.RecursionDepth, fbs.TreeNode.fromBytesVerified(bytes));

    // With higher max_depth it succeeds; with tight max_tables it errors cleanly.
    var v_deep = rt.Verifier.init(bytes);
    v_deep.max_depth = 128;
    const root_pos = try v_deep.verifyRoot(null);
    try fbs.TreeNode.verify(&v_deep, root_pos);

    var v_tight = rt.Verifier.init(bytes);
    v_tight.max_depth = 128;
    v_tight.max_tables = 10;
    const root_pos2 = try v_tight.verifyRoot(null);
    try std.testing.expectError(error.TooManyTables, fbs.TreeNode.verify(&v_tight, root_pos2));
}

test "stress: verifier fuzzing (all truncations and 2000 random mutations)" {
    const gpa = std.testing.allocator;
    const clean = try buildLargePayload(gpa, 30, true);
    defer gpa.free(clean);

    // 1. Every strict prefix truncation must fail cleanly with a VerifyError.
    for (0..clean.len) |prefix_len| {
        if (fbs.StressRoot.fromBytesVerified(clean[0..prefix_len])) |_| {
            return error.ExpectedVerificationFailureOnTruncatedBuffer;
        } else |err| switch (err) {
            error.OutOfBounds,
            error.Unaligned,
            error.InvalidVTable,
            error.InvalidString,
            error.InvalidUnion,
            error.RecursionDepth,
            error.TooManyTables,
            error.MissingRequiredField,
            error.InvalidFileIdentifier,
            => {},
        }
    }

    // 2. Deterministic PRNG byte mutations (single & multi-byte corruptions).
    const scratch = try gpa.dupe(u8, clean);
    defer gpa.free(scratch);

    var prng = std.Random.DefaultPrng.init(0x5EED_F00D_1234_5678);
    const rng = prng.random();

    for (0..2000) |_| {
        @memcpy(scratch, clean);
        const mutations = rng.intRangeAtMost(usize, 1, 4);
        for (0..mutations) |_| {
            const idx = rng.uintLessThan(usize, scratch.len);
            scratch[idx] ^= rng.intRangeAtMost(u8, 1, 255);
        }
        if (fbs.StressRoot.fromBytesVerified(scratch)) |_| {
            // Mutating unused padding/payload bytes can still produce a valid buffer.
        } else |_| {}
    }

    // 3. Missing required field rejection (KeywordAndDeprecated.label is required).
    var b = try rt.Builder.init(gpa, 64);
    defer b.deinit();
    const bad_kw = try fbs.KeywordAndDeprecated.create(&b, .{ .label = 0 });
    try b.finish(bad_kw, null);
    try std.testing.expectError(error.MissingRequiredField, fbs.KeywordAndDeprecated.fromBytesVerified(b.finishedBytes()));
}
