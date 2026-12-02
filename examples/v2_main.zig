const std = @import("std");
const rt = @import("fbs_rt");
const fbs = @import("world_fbs");

fn buildExampleWorld(gpa: std.mem.Allocator) ![]u8 {
    var b = try rt.Builder.init(gpa, 512);
    defer b.deinit();

    const sword = try b.createTable(fbs.Weapon, .{
        .name = try b.createStr("Iron Sword"),
        .damage = 35,
    });
    const bow = try b.createTable(fbs.Weapon, .{
        .name = try b.createStr("Longbow"),
    });

    const str_stat = try b.createTable(fbs.Stat, .{
        .name = try b.createStr("STR"),
        .value = 18,
    });
    const agi_stat = try b.createTable(fbs.Stat, .{
        .name = try b.createStr("AGI"),
    });

    const weapons = try b.createVec(fbs.Weapon, &.{ sword, bow });
    const stats = try b.createVec(fbs.Stat, &.{ str_stat, agi_stat });
    const inv = try b.createBytes(&.{ 0x01, 0x02, 0x0a, 0xff });
    const path = try b.createVec(fbs.Vec3, &.{
        .{ .x = 0, .y = 0, .z = 0 },
        .{ .x = 5, .y = 1, .z = -2 },
    });

    const dragon = try b.createTable(fbs.Monster, .{
        .pos = .{ .x = 10.5, .y = 2.0, .z = -4.25 },
        .mana = 300,
        .name = try b.createStr("Smaug"),
        .inventory = inv,
        .color = .Red,
        .weapons = weapons,
        .path = path,
        .stats = stats,
        .transform = .{
            .pos = .{ .x = 10.5, .y = 2.0, .z = -4.25 },
            .rot = 1.57,
            .scale = .{ .x = 2.0, .y = 2.0, .z = 2.0 },
        },
    });

    const loot = try b.createVec(rt.Str, &.{
        try b.createStr("Gold Coin"),
        try b.createStr("Health Potion"),
    });
    const chest = try b.createTable(fbs.Chest, .{
        .id = 42,
        .loot = loot,
    });
    const dagger = try b.createTable(fbs.Weapon, .{
        .name = try b.createStr("Dagger"),
        .damage = 12,
    });

    const entities = try b.createUnionVec(fbs.Entity, &.{
        .init(.Monster, dragon),
        .init(.Weapon, dagger),
        .init(.Chest, chest),
    });
    const grid = try b.createVec(fbs.Vec3, &.{
        .{ .x = 1, .y = 0, .z = 0 },
        .{ .x = 0, .y = 1, .z = 0 },
    });
    const flags = try b.createVec(bool, &.{ true, false, true });

    const root = try b.createTable(fbs.World, .{
        .id = 9001,
        .name = try b.createStr("Overworld"),
        .root_entity = .init(.Monster, dragon),
        .entities = entities,
        .grid = grid,
        .flags = flags,
    });

    try b.finishTable(fbs.World, root);
    return gpa.dupe(u8, b.finishedBytes());
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    const bytes = try buildExampleWorld(gpa);
    defer gpa.free(bytes);

    const world = try rt.openVerified(fbs.World, bytes);

    var out_buf: [1024]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(io, &out_buf);
    const w = &stdout_writer.interface;

    try w.print("[v2] World #{d}: {s} ({d} bytes)\n", .{
        world.get(.id),
        world.get(.name).?,
        bytes.len,
    });

    if (world.get(.root_entity)) |ent| {
        switch (ent) {
            .Monster => |m| {
                const p = m.get(.pos).?.unpack();
                const t = m.get(.transform).?.unpack();
                try w.print("  root_entity = Monster({s}, hp={d}, mana={d}, color={s}, pos=({d:.1},{d:.1},{d:.2}), scale=({d:.1},{d:.1},{d:.1}))\n", .{
                    m.get(.name).?,
                    m.get(.hp),
                    m.get(.mana),
                    @tagName(m.get(.color)),
                    p.x,
                    p.y,
                    p.z,
                    t.scale.x,
                    t.scale.y,
                    t.scale.z,
                });
            },
            else => {},
        }
    }

    if (world.get(.entities)) |entities| {
        try w.print("  entities ({d}):\n", .{entities.len});
        for (0..entities.len) |i| {
            switch (entities.at(i).?) {
                .Monster => |m| try w.print("    [{d}] Monster: {s}\n", .{ i, m.get(.name).? }),
                .Weapon => |wp| try w.print("    [{d}] Weapon: {s} (dmg {d})\n", .{ i, wp.get(.name).?, wp.get(.damage) }),
                .Chest => |c| {
                    const loot = c.get(.loot).?;
                    try w.print("    [{d}] Chest #{d}: {s}, {s}\n", .{ i, c.get(.id), loot.at(0), loot.at(1) });
                },
            }
        }
    }

    try w.flush();
}

test "v2 world example round-trip and verification" {
    const gpa = std.testing.allocator;
    const bytes = try buildExampleWorld(gpa);
    defer gpa.free(bytes);

    const world = try rt.openVerified(fbs.World, bytes);
    try std.testing.expectEqual(@as(u64, 9001), world.get(.id));
    try std.testing.expectEqualStrings("Overworld", world.get(.name).?);

    const dragon = world.get(.root_entity).?.Monster;
    try std.testing.expectEqualStrings("Smaug", dragon.get(.name).?);
    try std.testing.expectEqual(@as(i16, 100), dragon.get(.hp));
    try std.testing.expectEqual(@as(i16, 300), dragon.get(.mana));
    try std.testing.expect(!dragon.get(.friendly));
    try std.testing.expectEqual(fbs.Color.Red, dragon.get(.color));
    try std.testing.expectEqualSlices(u8, &.{ 0x01, 0x02, 0x0a, 0xff }, dragon.get(.inventory).?);

    const tr = dragon.get(.transform).?.unpack();
    try std.testing.expectApproxEqAbs(@as(f32, 10.5), tr.pos.x, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.57), tr.rot, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), tr.scale.z, 0.001);

    const weapons = dragon.get(.weapons).?;
    try std.testing.expectEqual(@as(usize, 2), weapons.len);
    try std.testing.expectEqualStrings("Iron Sword", weapons.at(0).get(.name).?);
    try std.testing.expectEqual(@as(i16, 35), weapons.at(0).get(.damage));
    try std.testing.expectEqualStrings("Longbow", weapons.at(1).get(.name).?);
    try std.testing.expectEqual(@as(i16, 25), weapons.at(1).get(.damage));

    const entities = world.get(.entities).?;
    try std.testing.expectEqual(@as(usize, 3), entities.len);
    try std.testing.expectEqualStrings("Dagger", entities.at(1).?.Weapon.get(.name).?);
    try std.testing.expectEqualStrings("Health Potion", entities.at(2).?.Chest.get(.loot).?.at(1));

    try std.testing.expectError(error.OutOfBounds, rt.openVerified(fbs.World, bytes[0..6]));
}
