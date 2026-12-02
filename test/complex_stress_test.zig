const std = @import("std");
const rt = @import("fbs_rt");
const fbs = @import("complex_stress_fbs");

fn buildNestedPayload(gpa: std.mem.Allocator, label: []const u8, score: i32) ![]u8 {
    var nb = try rt.Builder.init(gpa, 64);
    defer nb.deinit();
    const lbl = try nb.createString(label);
    const p = try fbs.App.Payload.create(&nb, .{ .label = lbl, .score = score });
    try nb.finish(p, null);
    return gpa.dupe(u8, nb.finishedBytes());
}

fn buildComplexBuffer(
    gpa: std.mem.Allocator,
    item_count: usize,
    record_count: usize,
    set_optionals: bool,
    single_item_mode: enum { payload, pos, text },
) ![]u8 {
    var b = try rt.Builder.init(gpa, 0);
    defer b.deinit();

    // Nested FlatBuffer bytes
    const nested_raw = try buildNestedPayload(gpa, "inner-payload", 777);
    defer gpa.free(nested_raw);
    const nested_buf_off = try b.createBytes(nested_raw);

    // 16-byte aligned byte vector
    const aligned_off = try b.createBytesAligned(&.{ 1, 2, 3, 4, 5, 6, 7, 8 }, 16);

    // Sorted records for lookupByKey binary search stress
    var rec_offs = try gpa.alloc(rt.Offset, record_count);
    defer gpa.free(rec_offs);
    for (0..record_count) |i| {
        var kbuf: [32]u8 = undefined;
        const k = try std.fmt.bufPrint(&kbuf, "key-{d:0>6}", .{i});
        const k_off = try b.createString(k);
        rec_offs[i] = try fbs.Common.Record.create(&b, .{
            .k = k_off,
            .val = @as(u64, i) * 17 + 3,
        });
    }
    const records_vec = try b.createOffsetVector(rec_offs);

    // Sorted payloads for lookupByKey
    const p0 = try fbs.App.Payload.create(&b, .{ .label = try b.createString("alpha"), .score = 10 });
    const p1 = try fbs.App.Payload.create(&b, .{ .label = try b.createString("beta"), .score = 20 });
    const p2 = try fbs.App.Payload.create(&b, .{ .label = try b.createString("gamma"), .score = 30 });
    const payloads_vec = try b.createOffsetVector(&.{ p0, p1, p2 });

    // Mixed union vector [AnyItem] containing table (Payload), struct (Common.Node), and string!
    var item_types = try gpa.alloc(fbs.App.AnyItemType, item_count);
    defer gpa.free(item_types);
    var item_vals = try gpa.alloc(rt.Offset, item_count);
    defer gpa.free(item_vals);

    for (0..item_count) |i| {
        switch (i % 3) {
            0 => {
                var lbuf: [32]u8 = undefined;
                const s = try std.fmt.bufPrint(&lbuf, "item-{d}", .{i});
                item_types[i] = .payload;
                item_vals[i] = try fbs.App.Payload.create(&b, .{
                    .label = try b.createString(s),
                    .score = @intCast(i),
                });
            },
            1 => {
                item_types[i] = .pos;
                item_vals[i] = try b.createStruct(fbs.Common.Node.Pack, .{
                    .coords = .{ @floatFromInt(i), 1.5, -2.5 },
                    .tag = @truncate(i),
                });
            },
            else => {
                var sbuf: [32]u8 = undefined;
                const s = try std.fmt.bufPrint(&sbuf, "str-{d}", .{i});
                item_types[i] = .text;
                item_vals[i] = try b.createString(s);
            },
        }
    }
    const items_type_off = try b.createScalarVector(fbs.App.AnyItemType, item_types);
    const items_val_off = try b.createOffsetVector(item_vals);

    // Single union field (table / struct / string)
    const single_item_type: fbs.App.AnyItemType = switch (single_item_mode) {
        .payload => .payload,
        .pos => .pos,
        .text => .text,
    };
    const single_item_off: rt.Offset = switch (single_item_mode) {
        .payload => try fbs.App.Payload.create(&b, .{
            .label = try b.createString("single-p"),
            .score = 123,
        }),
        .pos => try b.createStruct(fbs.Common.Node.Pack, .{
            .coords = .{ 9.0, 8.0, 7.0 },
            .tag = 0x5A,
        }),
        .text => try b.createString("single-text"),
    };

    const root_off = try fbs.App.ComplexRoot.create(&b, .{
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
        .aligned_bytes = aligned_off,
        .nested_buf = nested_buf_off,
        .name_hash = fbs.App.ComplexRoot.name_hashHash("hello-fbs"),
        .item_type = single_item_type,
        .item = single_item_off,
        .items_type = items_type_off,
        .items = items_val_off,
        .records = records_vec,
        .payloads = payloads_vec,
    });

    try b.finish(root_off, fbs.file_identifier);
    return gpa.dupe(u8, b.finishedBytes());
}

test "complex stress: includes, scoped namespaces, fixed arrays, bit_flags, optional scalars, float specials, nested_flatbuffer, key lookup, non-table unions" {
    const gpa = std.testing.allocator;

    // 1. Metadata & RPC service compile-time checks
    try std.testing.expectEqualStrings("CMPX", fbs.file_identifier);
    try std.testing.expectEqual(rt.RpcStreaming.client, fbs.App.Storage.Put.streaming);
    try std.testing.expect(fbs.App.Storage.Put.idempotent);
    try std.testing.expect(fbs.App.ComplexRoot.aligned_bytes_is_flexbuffer);
    try std.testing.expectEqual(@as(usize, 16), fbs.Common.Node.byte_size);
    try std.testing.expectEqual(@as(usize, 16), fbs.Common.Node.alignment);
    try std.testing.expectEqual(@as(u8, 1), @intFromEnum(fbs.Common.Perm.Read));
    try std.testing.expectEqual(@as(u8, 2), @intFromEnum(fbs.Common.Perm.Write));
    try std.testing.expectEqual(@as(u8, 8), @intFromEnum(fbs.Common.Perm.Exec));

    // 2. Test all 3 single-union variants (table, struct, string) + optional scalars absent/present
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

        const root = try fbs.App.ComplexRoot.fromBytesVerified(bytes);

        // Colliding Common.Node vs App.Node
        const a_node = root.a_node().?;
        try std.testing.expectEqualSlices(f32, &.{ 1.0, 2.0, 3.0 }, &a_node.coords().toArray());
        try std.testing.expectEqual(@as(u8, 7), a_node.tag());
        try std.testing.expectEqual(@as(u32, 0xCAFE), root.b_node().?.id());

        // Fixed array of nested structs inside Block
        const blk = root.block().?;
        try std.testing.expect(blk.active());
        try std.testing.expectEqual(@as(u8, 11), blk.nodes().at(0).tag());
        try std.testing.expectApproxEqAbs(@as(f32, 6.0), blk.nodes().at(1).coords().at(2), 1e-6);

        // Optional scalars (present vs null)
        if (cfg.set_opt) {
            try std.testing.expectEqual(@as(?i16, -15), root.opt_hp());
            try std.testing.expectEqual(@as(?fbs.Common.Perm, .Write), root.opt_perm());
        } else {
            try std.testing.expectEqual(@as(?i16, null), root.opt_hp());
            try std.testing.expectEqual(@as(?fbs.Common.Perm, null), root.opt_perm());
        }

        // bit_flags multi-flag default ("Read Exec" => 1 | 8 = 9)
        try std.testing.expectEqual(@as(u8, 9), @intFromEnum(root.perms()));

        // Float suffixes & special literals
        try std.testing.expectApproxEqAbs(@as(f32, 1.5), root.ratio(), 1e-6);
        try std.testing.expect(std.math.isPositiveInf(root.pos_inf()));
        try std.testing.expect(std.math.isNegativeInf(root.neg_inf()));
        try std.testing.expect(std.math.isNan(root.missing()));

        // force_align: 16 byte vector alignment in buffer
        const aligned = root.aligned_bytes().?;
        try std.testing.expectEqual(@as(usize, 8), aligned.len);
        const start_off = @intFromPtr(aligned.ptr) - @intFromPtr(bytes.ptr);
        try std.testing.expectEqual(@as(usize, 0), start_off % 16);

        // nested_flatbuffer
        const nested = root.nested_bufNested().?;
        try std.testing.expectEqualStrings("inner-payload", nested.label().?);
        try std.testing.expectEqual(@as(i32, 777), nested.score());

        // hash attribute helper
        try std.testing.expectEqual(rt.fnv1a_32("hello-fbs"), root.name_hash());

        // Single union variant
        const single = root.item().?;
        switch (cfg.mode) {
            .payload => {
                try std.testing.expect(single == .payload);
                try std.testing.expectEqualStrings("single-p", single.payload.label().?);
                try std.testing.expectEqual(@as(i32, 123), single.payload.score());
            },
            .pos => {
                try std.testing.expect(single == .pos);
                try std.testing.expectEqual(@as(u8, 0x5A), single.pos.tag());
                try std.testing.expectApproxEqAbs(@as(f32, 9.0), single.pos.coords().at(0), 1e-6);
            },
            .text => {
                try std.testing.expect(single == .text);
                try std.testing.expectEqualStrings("single-text", single.text);
            },
        }
    }
}

test "complex stress: 1500 mixed union vector (table/struct/string) + 1000 sorted key lookups" {
    const gpa = std.testing.allocator;
    const item_count: usize = 1500;
    const rec_count: usize = 1000;

    const bytes = try buildComplexBuffer(gpa, item_count, rec_count, true, .pos);
    defer gpa.free(bytes);

    const root = try fbs.App.ComplexRoot.fromBytesVerified(bytes);

    // Verify all 1500 mixed union items (table, struct, string)
    const items = root.items().?;
    try std.testing.expectEqual(item_count, items.len);
    for (0..item_count) |i| {
        const it = items.at(i).?;
        switch (i % 3) {
            0 => {
                try std.testing.expect(it == .payload);
                try std.testing.expectEqual(@as(i32, @intCast(i)), it.payload.score());
            },
            1 => {
                try std.testing.expect(it == .pos);
                try std.testing.expectEqual(@as(u8, @truncate(i)), it.pos.tag());
                try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(i)), it.pos.coords().at(0), 1e-4);
            },
            else => {
                try std.testing.expect(it == .text);
                var sbuf: [32]u8 = undefined;
                const expected = try std.fmt.bufPrint(&sbuf, "str-{d}", .{i});
                try std.testing.expectEqualStrings(expected, it.text);
            },
        }
    }

    // Binary search lookupByKey across all 1000 sorted records + misses
    const records = root.records().?;
    for (0..rec_count) |i| {
        var kbuf: [32]u8 = undefined;
        const k = try std.fmt.bufPrint(&kbuf, "key-{d:0>6}", .{i});
        const rec = fbs.Common.Record.lookupByKey(records, k).?;
        try std.testing.expectEqual(@as(u64, i) * 17 + 3, rec.val());
    }
    try std.testing.expectEqual(@as(?fbs.Common.Record, null), fbs.Common.Record.lookupByKey(records, "key-999999"));
    try std.testing.expectEqual(@as(?fbs.Common.Record, null), fbs.Common.Record.lookupByKey(records, "aaa"));

    const payloads = root.payloads().?;
    try std.testing.expectEqual(@as(i32, 20), fbs.App.Payload.lookupByKey(payloads, "beta").?.score());
    try std.testing.expectEqual(@as(?fbs.App.Payload, null), fbs.App.Payload.lookupByKey(payloads, "delta"));
}

test "complex stress: verifier fuzzing across nested structs, fixed arrays, aligned vectors, and mixed unions" {
    const gpa = std.testing.allocator;
    const clean = try buildComplexBuffer(gpa, 30, 32, true, .text);
    defer gpa.free(clean);

    // Exhaustive truncation check
    for (0..clean.len) |prefix| {
        if (fbs.App.ComplexRoot.fromBytesVerified(clean[0..prefix])) |_| {
            return error.ExpectedVerificationFailureOnTruncatedBuffer;
        } else |_| {}
    }

    // 3000 random PRNG byte mutations
    const scratch = try gpa.dupe(u8, clean);
    defer gpa.free(scratch);
    var prng = std.Random.DefaultPrng.init(0xC0FF_EE12_3456_789A);
    const rng = prng.random();

    for (0..3000) |_| {
        @memcpy(scratch, clean);
        const flips = rng.intRangeAtMost(usize, 1, 5);
        for (0..flips) |_| {
            const idx = rng.uintLessThan(usize, scratch.len);
            scratch[idx] ^= rng.intRangeAtMost(u8, 1, 255);
        }
        if (fbs.App.ComplexRoot.fromBytesVerified(scratch)) |_| {} else |_| {}
    }
}

test "complex stress: out-of-order field ids, numeric key lookup, size-prefixed with file_id, targeted verifier errors" {
    const gpa = std.testing.allocator;
    var b = try rt.Builder.init(gpa, 128);
    defer b.deinit();

    // Build 500 NumKeyed tables with out-of-order explicit field IDs (id: 0, 2, 1)
    var nk_offs: [500]rt.Offset = undefined;
    for (0..500) |i| {
        var nbuf: [24]u8 = undefined;
        const note = try std.fmt.bufPrint(&nbuf, "n-{d}", .{i});
        nk_offs[i] = try fbs.App.NumKeyed.create(&b, .{
            .id = @as(u64, i) * 10 + 5,
            .tag = @truncate(i),
            .note = try b.createString(note),
        });
    }
    const nk_vec = try b.createOffsetVector(&nk_offs);
    const root_off = try fbs.App.ComplexRoot.create(&b, .{
        .num_keyed = nk_vec,
    });
    try b.finishSizePrefixed(root_off, fbs.file_identifier);

    const framed = b.finishedBytes();
    const declared_len = rt.readScalar(rt.UOffset, framed, 0);
    try std.testing.expectEqual(@as(usize, framed.len - 4), declared_len);

    const payload = framed[4..];
    try std.testing.expectEqualStrings("CMPX", rt.Table.fileIdentifier(payload).?);

    const root = try fbs.App.ComplexRoot.fromBytesVerified(payload);
    const nks = root.num_keyed().?;
    try std.testing.expectEqual(@as(usize, 500), nks.len);
    for (0..500) |i| {
        const hit = fbs.App.NumKeyed.lookupByKey(nks, @as(u64, i) * 10 + 5).?;
        try std.testing.expectEqual(@as(u8, @truncate(i)), hit.tag());
        var nbuf: [24]u8 = undefined;
        const expected = try std.fmt.bufPrint(&nbuf, "n-{d}", .{i});
        try std.testing.expectEqualStrings(expected, hit.note().?);
    }
    try std.testing.expectEqual(@as(?fbs.App.NumKeyed, null), fbs.App.NumKeyed.lookupByKey(nks, 4));
    try std.testing.expectEqual(@as(?fbs.App.NumKeyed, null), fbs.App.NumKeyed.lookupByKey(nks, 999999));

    // InvalidFileIdentifier
    const bad_id = try gpa.dupe(u8, payload);
    defer gpa.free(bad_id);
    bad_id[4] = 'X';
    try std.testing.expectError(error.InvalidFileIdentifier, fbs.App.ComplexRoot.fromBytesVerified(bad_id));

    // InvalidString (overwrite NUL terminator of a Payload string)
    b.reset();
    const s_off = try b.createString("abc");
    const p_off = try fbs.App.Payload.create(&b, .{ .label = s_off });
    try b.finish(p_off, null);
    const p_bytes = try gpa.dupe(u8, b.finishedBytes());
    defer gpa.free(p_bytes);
    const p_tbl = rt.Table.root(p_bytes);
    const str_target = p_tbl.getOffsetTarget(0).?;
    const str_len = rt.readScalar(rt.UOffset, p_bytes, str_target);
    p_bytes[str_target + 4 + str_len] = '!';
    try std.testing.expectError(error.InvalidString, fbs.App.Payload.fromBytesVerified(p_bytes));
}
