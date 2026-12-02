const std = @import("std");
const rt = @import("fbs_rt");
const fbs = @import("world_fbs");

fn buildExampleWorld(gpa: std.mem.Allocator) ![]u8 {
    var b = try rt.Builder.init(gpa, 512);
    defer b.deinit();

    // Child tables (built bottom-up before parents that reference them).
    const sword_name = try b.createString("Iron Sword");
    const sword_off = try fbs.Weapon.create(&b, .{
        .name = sword_name,
        .damage = 35,
    });

    const bow_name = try b.createString("Longbow");
    const bow_off = try fbs.Weapon.create(&b, .{
        .name = bow_name,
        // Uses schema default damage = 25
    });

    const str_stat = try fbs.Stat.create(&b, .{
        .name = try b.createString("STR"),
        .value = 18,
    });
    const agi_stat = try fbs.Stat.create(&b, .{
        .name = try b.createString("AGI"),
        // Uses schema default value = 10
    });

    const monster_weapons = try b.createOffsetVector(&.{ sword_off, bow_off });
    const monster_stats = try b.createOffsetVector(&.{ str_stat, agi_stat });
    const monster_inv = try b.createBytes(&.{ 0x01, 0x02, 0x0a, 0xff });
    const monster_path = try b.createStructVector(fbs.Vec3.Pack, &.{
        .{ .x = 0, .y = 0, .z = 0 },
        .{ .x = 5, .y = 1, .z = -2 },
    });

    const dragon_name = try b.createString("Smaug");
    const dragon_off = try fbs.Monster.create(&b, .{
        .pos = .{ .x = 10.5, .y = 2.0, .z = -4.25 },
        .mana = 300,
        .name = dragon_name,
        .inventory = monster_inv,
        .color = .Red,
        .weapons = monster_weapons,
        .path = monster_path,
        .stats = monster_stats,
        .transform = .{
            .pos = .{ .x = 10.5, .y = 2.0, .z = -4.25 },
            .rot = 1.57,
            .scale = .{ .x = 2.0, .y = 2.0, .z = 2.0 },
        },
    });

    const loot_vec = try b.createOffsetVector(&.{
        try b.createString("Gold Coin"),
        try b.createString("Health Potion"),
    });
    const chest_off = try fbs.Chest.create(&b, .{
        .id = 42,
        .loot = loot_vec,
    });

    const stray_weapon_off = try fbs.Weapon.create(&b, .{
        .name = try b.createString("Dagger"),
        .damage = 12,
    });

    // Union vector: parallel vector of EntityType tags and table offsets.
    const entity_types = try b.createScalarVector(fbs.EntityType, &.{
        .Monster,
        .Weapon,
        .Chest,
    });
    const entity_vals = try b.createOffsetVector(&.{
        dragon_off,
        stray_weapon_off,
        chest_off,
    });

    const grid = try b.createStructVector(fbs.Vec3.Pack, &.{
        .{ .x = 1, .y = 0, .z = 0 },
        .{ .x = 0, .y = 1, .z = 0 },
    });
    const flags = try b.createScalarVector(bool, &.{ true, false, true });
    const world_name = try b.createString("Overworld");

    const root_off = try fbs.World.create(&b, .{
        .id = 9001,
        .name = world_name,
        .root_entity_type = .Monster,
        .root_entity = dragon_off,
        .entities_type = entity_types,
        .entities = entity_vals,
        .grid = grid,
        .flags = flags,
    });

    try b.finish(root_off, fbs.file_identifier);
    return gpa.dupe(u8, b.finishedBytes());
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    const bytes = try buildExampleWorld(gpa);
    defer gpa.free(bytes);

    // Verify untrusted buffer and obtain typed zero-copy root view.
    const world = try fbs.World.fromBytesVerified(bytes);

    var out_buf: [1024]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(io, &out_buf);
    const w = &stdout_writer.interface;

    try w.print("World #{d}: {s} ({d} bytes)\n", .{
        world.id(),
        world.name().?,
        bytes.len,
    });

    if (world.root_entity()) |ent| {
        switch (ent) {
            .Monster => |m| {
                const p = m.pos().?;
                const t = m.transform().?;
                try w.print("  root_entity = Monster({s}, hp={d}, mana={d}, color={s}, pos=({d:.1},{d:.1},{d:.2}), scale=({d:.1},{d:.1},{d:.1}))\n", .{
                    m.name().?,
                    m.hp(),
                    m.mana(),
                    @tagName(m.color()),
                    p.x(),
                    p.y(),
                    p.z(),
                    t.scale().x(),
                    t.scale().y(),
                    t.scale().z(),
                });
            },
            else => {},
        }
    }

    if (world.entities()) |entities| {
        try w.print("  entities ({d}):\n", .{entities.len});
        for (0..entities.len) |i| {
            switch (entities.at(i).?) {
                .Monster => |m| try w.print("    [{d}] Monster: {s}\n", .{ i, m.name().? }),
                .Weapon => |wp| try w.print("    [{d}] Weapon: {s} (dmg {d})\n", .{ i, wp.name().?, wp.damage() }),
                .Chest => |c| {
                    const loot = c.loot().?;
                    try w.print("    [{d}] Chest #{d}: {s}, {s}\n", .{ i, c.id(), loot.at(0), loot.at(1) });
                },
            }
        }
    }

    try w.flush();
}

test "world example round-trip and verification" {
    const gpa = std.testing.allocator;
    const bytes = try buildExampleWorld(gpa);
    defer gpa.free(bytes);

    try std.testing.expectEqualStrings("GMWD", rt.Table.fileIdentifier(bytes).?);

    const world = try fbs.World.fromBytesVerified(bytes);
    try std.testing.expectEqual(@as(u64, 9001), world.id());
    try std.testing.expectEqualStrings("Overworld", world.name().?);

    // Single union
    const root_ent = world.root_entity().?;
    try std.testing.expect(root_ent == .Monster);
    const dragon = root_ent.Monster;
    try std.testing.expectEqualStrings("Smaug", dragon.name().?);
    try std.testing.expectEqual(@as(i16, 100), dragon.hp()); // default
    try std.testing.expectEqual(@as(i16, 300), dragon.mana());
    try std.testing.expect(!dragon.friendly()); // default
    try std.testing.expectEqual(fbs.Color.Red, dragon.color());
    try std.testing.expectEqualSlices(u8, &.{ 0x01, 0x02, 0x0a, 0xff }, dragon.inventory().?);

    // Nested struct
    const tr = dragon.transform().?;
    try std.testing.expectApproxEqAbs(@as(f32, 10.5), tr.pos().x(), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.57), tr.rot(), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), tr.scale().z(), 0.001);

    // Table vectors with defaults
    const weapons = dragon.weapons().?;
    try std.testing.expectEqual(@as(usize, 2), weapons.len);
    try std.testing.expectEqualStrings("Iron Sword", weapons.at(0).name().?);
    try std.testing.expectEqual(@as(i16, 35), weapons.at(0).damage());
    try std.testing.expectEqualStrings("Longbow", weapons.at(1).name().?);
    try std.testing.expectEqual(@as(i16, 25), weapons.at(1).damage());

    const stats = dragon.stats().?;
    try std.testing.expectEqual(@as(usize, 2), stats.len);
    try std.testing.expectEqualStrings("STR", stats.at(0).name().?);
    try std.testing.expectEqual(@as(i32, 18), stats.at(0).value());
    try std.testing.expectEqualStrings("AGI", stats.at(1).name().?);
    try std.testing.expectEqual(@as(i32, 10), stats.at(1).value());

    // Struct vector
    const path = dragon.path().?;
    try std.testing.expectEqual(@as(usize, 2), path.len);
    try std.testing.expectApproxEqAbs(@as(f32, -2.0), path.at(1).z(), 0.001);

    // Union vector
    const entities = world.entities().?;
    try std.testing.expectEqual(@as(usize, 3), entities.len);
    try std.testing.expect(entities.at(0).? == .Monster);
    try std.testing.expect(entities.at(1).? == .Weapon);
    try std.testing.expectEqualStrings("Dagger", entities.at(1).?.Weapon.name().?);
    try std.testing.expect(entities.at(2).? == .Chest);
    try std.testing.expectEqual(@as(u32, 42), entities.at(2).?.Chest.id());
    try std.testing.expectEqualStrings("Health Potion", entities.at(2).?.Chest.loot().?.at(1));

    // Scalar & struct vectors on root
    try std.testing.expectEqual(@as(usize, 2), world.grid().?.len);
    const flags = world.flags().?;
    try std.testing.expectEqual(@as(usize, 3), flags.len);
    try std.testing.expect(flags.at(0));
    try std.testing.expect(!flags.at(1));
    try std.testing.expect(flags.at(2));

    // Verifier catches truncated buffer
    try std.testing.expectError(error.OutOfBounds, fbs.World.fromBytesVerified(bytes[0..6]));
}
