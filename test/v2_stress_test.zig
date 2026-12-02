const std = @import("std");
const rt = @import("fbs_rt");
const fbs = @import("complex_stress_fbs");

fn buildNestedPayload(gpa: std.mem.Allocator, label: []const u8, score: i32) ![]u8 {
    var nb = try rt.Builder.init(gpa, 64);
    defer nb.deinit();
    const p = try nb.createTable(fbs.App.Payload, .{
        .label = try nb.createStr(label),
        .score = score,
    });
    try nb.finishTable(fbs.App.Payload, p);
    return gpa.dupe(u8, nb.finishedBytes());
}

fn buildComplexBuffer(
    gpa: std.mem.Allocator,
    item_count: usize,
    record_count: usize,
    set_optionals: bool,
    single_mode: enum { payload, pos, text },
) ![]u8 {
    var b = try rt.Builder.init(gpa, 0);
    defer b.deinit();

    const nested_raw = try buildNestedPayload(gpa, "inner-payload", 777);
    defer gpa.free(nested_raw);
    const nested_bytes = try b.createBytes(nested_raw);

    const aligned = try b.createBytesFor(fbs.App.ComplexRoot, .aligned_bytes, &.{ 1, 2, 3, 4, 5, 6, 7, 8 });

    const rec_offs = try gpa.alloc(rt.Ref(fbs.Common.Record), record_count);
    defer gpa.free(rec_offs);
    for (0..record_count) |i| {
        var kbuf: [32]u8 = undefined;
        const k = try std.fmt.bufPrint(&kbuf, "key-{d:0>6}", .{i});
        rec_offs[i] = try b.createTable(fbs.Common.Record, .{
            .k = try b.createStr(k),
            .val = @as(u64, i) * 17 + 3,
        });
    }
    const records_vec = try b.createVec(fbs.Common.Record, rec_offs);

    const p0 = try b.createTable(fbs.App.Payload, .{ .label = try b.createStr("alpha"), .score = 10 });
    const p1 = try b.createTable(fbs.App.Payload, .{ .label = try b.createStr("beta"), .score = 20 });
    const p2 = try b.createTable(fbs.App.Payload, .{ .label = try b.createStr("gamma"), .score = 30 });
    const payloads_vec = try b.createVec(fbs.App.Payload, &.{ p0, p1, p2 });

    const item_inputs = try gpa.alloc(rt.Union(fbs.App.AnyItem), item_count);
    defer gpa.free(item_inputs);
    for (0..item_count) |i| {
        switch (i % 3) {
            0 => {
                var lbuf: [32]u8 = undefined;
                const s = try std.fmt.bufPrint(&lbuf, "item-{d}", .{i});
                const pl = try b.createTable(fbs.App.Payload, .{
                    .label = try b.createStr(s),
                    .score = @intCast(i),
                });
                item_inputs[i] = .init(.payload, pl);
            },
            1 => {
                const nd = try b.createStruct(fbs.Common.Node, .{
                    .coords = .{ @floatFromInt(i), 1.5, -2.5 },
                    .tag = @truncate(i),
                });
                item_inputs[i] = .init(.pos, nd);
            },
            else => {
                var sbuf: [32]u8 = undefined;
                const s = try std.fmt.bufPrint(&sbuf, "str-{d}", .{i});
                item_inputs[i] = .init(.text, try b.createStr(s));
            },
        }
    }
    const items_vec = try b.createUnionVec(fbs.App.AnyItem, item_inputs);

    const single_item: rt.Union(fbs.App.AnyItem) = switch (single_mode) {
        .payload => .init(.payload, try b.createTable(fbs.App.Payload, .{
            .label = try b.createStr("single-p"),
            .score = 123,
        })),
        .pos => .init(.pos, try b.createStruct(fbs.Common.Node, .{
            .coords = .{ 9.0, 8.0, 7.0 },
            .tag = 0x5A,
        })),
        .text => .init(.text, try b.createStr("single-text")),
    };

    const root = try b.createTable(fbs.App.ComplexRoot, .{
        .a_node = .{ .coords = .{ 1.0, 2.0, 3.0 }, .tag = 7 },
        .b_node = .{ .id = 0xCAFE },
        .block = .{
            .nodes = .{
                .{ .coords = .{ 1, 2, 3 }, .tag = 11 },
                .{ .coords = .{ 4, 5, 6 }, .tag = 22 },
            },
            .active = true,
        },
        .opt_hp = if (set_optionals) -15 else null,
        .opt_perm = if (set_optionals) .Write else null,
        .aligned_bytes = aligned,
        .nested_buf = nested_bytes,
        .name_hash = rt.hashField(fbs.App.ComplexRoot, .name_hash, "hello-fbs"),
        .item = single_item,
        .items = items_vec,
        .records = records_vec,
        .payloads = payloads_vec,
    });
    try b.finishTable(fbs.App.ComplexRoot, root);
    return gpa.dupe(u8, b.finishedBytes());
}

test "v2 complex stress: includes, scoped namespaces, fixed arrays, bit_flags, optional scalars, float specials, nested fbs, rpc" {
    const gpa = std.testing.allocator;

    try std.testing.expectEqualStrings("CMPX", fbs.file_identifier);
    try std.testing.expectEqual(rt.RpcStreaming.client, fbs.App.Storage.Put.streaming);
    try std.testing.expect(fbs.App.Storage.Put.idempotent);
    try std.testing.expectEqual(@as(usize, 16), rt.structLayout(fbs.Common.Node).byte_size);
    try std.testing.expectEqual(@as(usize, 16), rt.structLayout(fbs.Common.Node).alignment);
    try std.testing.expect(fbs.Common.Perm.has(@fromBackingInt(9), .Read));
    try std.testing.expect(fbs.Common.Perm.has(@fromBackingInt(9), .Exec));
    try std.testing.expect(!fbs.Common.Perm.has(@fromBackingInt(9), .Write));

    for ([_]struct { set_opt: bool, mode: enum { payload, pos, text } }{
        .{ .set_opt = true, .mode = .payload },
        .{ .set_opt = false, .mode = .pos },
        .{ .set_opt = false, .mode = .text },
    }) |cfg| {
        const bytes = try buildComplexBuffer(gpa, 12, 16, cfg.set_opt, switch (cfg.mode) {
            .payload => .payload,
            .pos => .pos,
            .text => .text,
        });
        defer gpa.free(bytes);

        const root = try rt.openVerified(fbs.App.ComplexRoot, bytes);

        const a_node = root.get(.a_node).?;
        try std.testing.expectEqualSlices(f32, &.{ 1.0, 2.0, 3.0 }, &a_node.get(.coords).toArray());
        try std.testing.expectEqual(@as(u8, 7), a_node.get(.tag));
        try std.testing.expectEqual(@as(u32, 0xCAFE), root.get(.b_node).?.get(.id));

        const blk = root.get(.block).?;
        try std.testing.expect(blk.get(.active));
        try std.testing.expectEqual(@as(u8, 11), blk.get(.nodes).at(0).get(.tag));
        try std.testing.expectApproxEqAbs(@as(f32, 6.0), blk.get(.nodes).at(1).get(.coords).at(2), 1e-6);

        if (cfg.set_opt) {
            try std.testing.expectEqual(@as(?i16, -15), root.get(.opt_hp));
            try std.testing.expectEqual(@as(?fbs.Common.Perm, .Write), root.get(.opt_perm));
        } else {
            try std.testing.expectEqual(@as(?i16, null), root.get(.opt_hp));
            try std.testing.expectEqual(@as(?fbs.Common.Perm, null), root.get(.opt_perm));
        }

        try std.testing.expectEqual(@as(u8, 9), @intFromEnum(root.get(.perms)));
        try std.testing.expectApproxEqAbs(@as(f32, 1.5), root.get(.ratio), 1e-6);
        try std.testing.expect(std.math.isPositiveInf(root.get(.pos_inf)));
        try std.testing.expect(std.math.isNegativeInf(root.get(.neg_inf)));
        try std.testing.expect(std.math.isNan(root.get(.missing)));

        const aligned = root.get(.aligned_bytes).?;
        const start_off = @intFromPtr(aligned.ptr) - @intFromPtr(bytes.ptr);
        try std.testing.expectEqual(@as(usize, 0), start_off % 16);

        const nested = (try root.getNestedVerified(.nested_buf)).?;
        try std.testing.expectEqualStrings("inner-payload", nested.get(.label).?);
        try std.testing.expectEqual(@as(i32, 777), nested.get(.score));

        try std.testing.expectEqual(rt.fnv1a_32("hello-fbs"), root.get(.name_hash));

        const single = root.get(.item).?;
        switch (cfg.mode) {
            .payload => {
                try std.testing.expect(single == .payload);
                try std.testing.expectEqualStrings("single-p", single.payload.get(.label).?);
                try std.testing.expectEqual(@as(i32, 123), single.payload.get(.score));
            },
            .pos => {
                try std.testing.expect(single == .pos);
                try std.testing.expectEqual(@as(u8, 0x5A), single.pos.get(.tag));
                try std.testing.expectApproxEqAbs(@as(f32, 9.0), single.pos.get(.coords).at(0), 1e-6);
            },
            .text => {
                try std.testing.expect(single == .text);
                try std.testing.expectEqualStrings("single-text", single.text);
            },
        }
    }
}

test "v2 complex stress: 1500 mixed union vector + 1000 sorted key lookups" {
    const gpa = std.testing.allocator;
    const item_count: usize = 1500;
    const rec_count: usize = 1000;

    const bytes = try buildComplexBuffer(gpa, item_count, rec_count, true, .pos);
    defer gpa.free(bytes);

    const root = try rt.openVerified(fbs.App.ComplexRoot, bytes);

    const items = root.get(.items).?;
    try std.testing.expectEqual(item_count, items.len);
    for (0..item_count) |i| {
        const it = items.at(i).?;
        switch (i % 3) {
            0 => try std.testing.expectEqual(@as(i32, @intCast(i)), it.payload.get(.score)),
            1 => {
                try std.testing.expectEqual(@as(u8, @truncate(i)), it.pos.get(.tag));
                try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(i)), it.pos.get(.coords).at(0), 1e-4);
            },
            else => {
                var sbuf: [32]u8 = undefined;
                const expected = try std.fmt.bufPrint(&sbuf, "str-{d}", .{i});
                try std.testing.expectEqualStrings(expected, it.text);
            },
        }
    }

    const records = root.get(.records).?;
    for (0..rec_count) |i| {
        var kbuf: [32]u8 = undefined;
        const k = try std.fmt.bufPrint(&kbuf, "key-{d:0>6}", .{i});
        const rec = rt.lookupByKey(fbs.Common.Record, records, k).?;
        try std.testing.expectEqual(@as(u64, i) * 17 + 3, rec.get(.val));
    }
    try std.testing.expectEqual(@as(?rt.View(fbs.Common.Record), null), rt.lookupByKey(fbs.Common.Record, records, "key-999999"));

    const payloads = root.get(.payloads).?;
    try std.testing.expectEqual(@as(i32, 20), rt.lookupByKey(fbs.App.Payload, payloads, "beta").?.get(.score));
    try std.testing.expectEqual(@as(?rt.View(fbs.App.Payload), null), rt.lookupByKey(fbs.App.Payload, payloads, "delta"));
}

test "v2 complex stress: out-of-order field ids, numeric key lookup, size-prefixed, builder reset, and fuzzing" {
    const gpa = std.testing.allocator;
    var b = try rt.Builder.init(gpa, 128);
    defer b.deinit();

    var nk_offs: [500]rt.Ref(fbs.App.NumKeyed) = undefined;
    for (0..500) |i| {
        var nbuf: [24]u8 = undefined;
        const note = try std.fmt.bufPrint(&nbuf, "n-{d}", .{i});
        nk_offs[i] = try b.createTable(fbs.App.NumKeyed, .{
            .id = @as(u64, i) * 10 + 5,
            .tag = @truncate(i),
            .note = try b.createStr(note),
        });
    }
    const nk_vec = try b.createVec(fbs.App.NumKeyed, &nk_offs);
    const root_off = try b.createTable(fbs.App.ComplexRoot, .{
        .num_keyed = nk_vec,
    });
    try b.finishTableSizePrefixed(fbs.App.ComplexRoot, root_off);

    const framed = b.finishedBytes();
    const declared_len = rt.readScalar(rt.UOffset, framed, 0);
    try std.testing.expectEqual(@as(usize, framed.len - 4), declared_len);

    const root = try rt.openVerifiedSizePrefixed(fbs.App.ComplexRoot, framed);
    const nks = root.get(.num_keyed).?;
    try std.testing.expectEqual(@as(usize, 500), nks.len);
    for (0..500) |i| {
        const hit = rt.lookupByKey(fbs.App.NumKeyed, nks, @as(u64, i) * 10 + 5).?;
        try std.testing.expectEqual(@as(u8, @truncate(i)), hit.get(.tag));
    }
    try std.testing.expectEqual(@as(?rt.View(fbs.App.NumKeyed), null), rt.lookupByKey(fbs.App.NumKeyed, nks, 4));

    // Reuse builder across 200 resets
    for (0..200) |iter| {
        b.reset();
        b.force_defaults = (iter % 2 == 1);
        const r = try b.createTable(fbs.App.NumKeyed, .{
            .id = @intCast(iter),
            .tag = @truncate(iter),
            .note = try b.createStr("reuse"),
        });
        try b.finishTable(fbs.App.NumKeyed, r);
        const v = try rt.openVerifiedNoId(fbs.App.NumKeyed, b.finishedBytes());
        try std.testing.expectEqual(@as(u64, iter), v.get(.id));
    }

    // Exhaustive truncation + 2500 PRNG byte mutations
    const clean = try buildComplexBuffer(gpa, 24, 24, true, .text);
    defer gpa.free(clean);
    for (0..clean.len) |prefix| {
        if (rt.openVerified(fbs.App.ComplexRoot, clean[0..prefix])) |_| {
            return error.ExpectedVerificationFailureOnTruncatedBuffer;
        } else |_| {}
    }

    const scratch = try gpa.dupe(u8, clean);
    defer gpa.free(scratch);
    var prng = std.Random.DefaultPrng.init(0x7256_B00B_1234_5678);
    const rng = prng.random();
    for (0..2500) |_| {
        @memcpy(scratch, clean);
        const flips = rng.intRangeAtMost(usize, 1, 5);
        for (0..flips) |_| {
            const idx = rng.uintLessThan(usize, scratch.len);
            scratch[idx] ^= rng.intRangeAtMost(u8, 1, 255);
        }
        if (rt.openVerified(fbs.App.ComplexRoot, scratch)) |_| {} else |_| {}
    }
}
