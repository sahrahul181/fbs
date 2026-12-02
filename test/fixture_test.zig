const std = @import("std");
const rt = @import("fbs_rt");
const fbs = @import("fixture_fbs");

test "fixture round-trip: keyword decls, namespace reset, bit_flags, fixed arrays, non-table unions, sorted keys, JSON" {
    const gpa = std.testing.allocator;
    var b = try rt.Builder.init(gpa, 256);
    defer b.deinit();

    const e_b = try b.createTable(fbs.@"error", .{ .k = try b.createStr("beta"), .val = 2 });
    const e_a = try b.createTable(fbs.@"error", .{ .k = try b.createStr("alpha"), .val = 1 });
    const sorted = try b.createSortedVec(fbs.@"error", &.{ e_b, e_a });

    const s_ref = try b.createStruct(fbs.@"align", .{
        .coords = .{ 1.0, 2.0, 3.0 },
        .mask = fbs.@"struct".merge(.Read, .Write),
    });
    const u_vec = try b.createUnionVec(fbs.@"type", &.{
        .init(.err, e_a),
        .init(.aln, s_ref),
        .init(.txt, try b.createStr("hi")),
        .{ .tag = 99, .off = 0 }, // forward-compatible unknown tag
    });

    const root_ref = try b.createTable(fbs.GlobalFixture, .{
        .u = .init(.aln, s_ref),
        .items = u_vec,
        .sorted = sorted,
        .s = .{ .coords = .{ 4, 5, 6 }, .mask = .Exec },
    });
    try b.finishTable(fbs.GlobalFixture, root_ref);

    const view = try rt.openVerified(fbs.GlobalFixture, b.finishedBytes());
    try std.testing.expect(view.get(.flags).has(.Read));
    try std.testing.expect(view.get(.flags).has(.Exec));
    try std.testing.expect(!view.get(.flags).has(.Write));
    try std.testing.expectEqualSlices(f32, &.{ 4, 5, 6 }, &view.get(.s).?.get(.coords).toArray());
    try std.testing.expectEqual(@as(f32, 2.0), view.get(.u).?.aln.get(.coords).at(1));

    const sorted_view = view.get(.sorted).?;
    try std.testing.expectEqual(@as(i32, 1), rt.lookupByKey(fbs.@"error", sorted_view, "alpha").?.get(.val));
    try std.testing.expectEqual(@as(i32, 2), rt.lookupByKey(fbs.@"error", sorted_view, "beta").?.get(.val));

    const json = try rt.toJsonAlloc(fbs.GlobalFixture, gpa, view, .{});
    defer gpa.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"items_type\":[\"err\",\"aln\",\"txt\",99]") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"u_type\":\"aln\"") != null);
}
