const std = @import("std");

pub const UOffset = u32;
pub const SOffset = i32;
pub const VOffset = u16;
pub const Offset = u32;

pub const VerifyError = error{
    OutOfBounds,
    Unaligned,
    InvalidVTable,
    InvalidString,
    InvalidUnion,
    RecursionDepth,
    TooManyTables,
    MissingRequiredField,
    InvalidFileIdentifier,
};

pub const RpcStreaming = enum {
    none,
    client,
    server,
    bidi,
};

pub inline fn voffsetFor(comptime id: u16) VOffset {
    return 4 + id * 2;
}

pub fn splatArray(comptime N: usize, comptime T: type, val: T) [N]T {
    var arr: [N]T = undefined;
    for (&arr) |*elem| elem.* = val;
    return arr;
}

pub inline fn orderScalar(comptime T: type, a: T, b: T) std.math.Order {
    return switch (@typeInfo(T)) {
        .bool => std.math.order(@intFromBool(a), @intFromBool(b)),
        .int, .float => std.math.order(a, b),
        .@"enum" => std.math.order(@backingInt(a), @backingInt(b)),
        else => @compileError("unsupported key scalar type: " ++ @typeName(T)),
    };
}

pub fn fnv1_32(bytes: []const u8) u32 {
    var h: u32 = 0x811c9dc5;
    for (bytes) |b| h = (h *% 0x01000193) ^ b;
    return h;
}

pub fn fnv1a_32(bytes: []const u8) u32 {
    var h: u32 = 0x811c9dc5;
    for (bytes) |b| h = (h ^ b) *% 0x01000193;
    return h;
}

pub fn fnv1_64(bytes: []const u8) u64 {
    var h: u64 = 0xcbf29ce484222325;
    for (bytes) |b| h = (h *% 0x00000100000001b3) ^ b;
    return h;
}

pub fn fnv1a_64(bytes: []const u8) u64 {
    var h: u64 = 0xcbf29ce484222325;
    for (bytes) |b| h = (h ^ b) *% 0x00000100000001b3;
    return h;
}

pub inline fn readScalar(comptime T: type, buf: []const u8, pos: usize) T {
    return switch (@typeInfo(T)) {
        .bool => buf[pos] != 0,
        .int => std.mem.readInt(T, buf[pos..][0..@sizeOf(T)], .little),
        .float => blk: {
            const IntT = if (T == f32) u32 else if (T == f64) u64 else @compileError("unsupported float");
            break :blk @bitCast(std.mem.readInt(IntT, buf[pos..][0..@sizeOf(IntT)], .little));
        },
        .@"enum" => |e| @fromBackingInt(std.mem.readInt(e.tag_type, buf[pos..][0..@sizeOf(e.tag_type)], .little)),
        else => @compileError("unsupported scalar type: " ++ @typeName(T)),
    };
}

pub inline fn writeScalar(comptime T: type, dst: []u8, val: T) void {
    switch (@typeInfo(T)) {
        .bool => dst[0] = @intFromBool(val),
        .int => std.mem.writeInt(T, dst[0..@sizeOf(T)], val, .little),
        .float => {
            const IntT = if (T == f32) u32 else if (T == f64) u64 else @compileError("unsupported float");
            std.mem.writeInt(IntT, dst[0..@sizeOf(IntT)], @bitCast(val), .little);
        },
        .@"enum" => |e| std.mem.writeInt(e.tag_type, dst[0..@sizeOf(e.tag_type)], @backingInt(val), .little),
        else => @compileError("unsupported scalar type: " ++ @typeName(T)),
    }
}

pub inline fn readStringAt(buf: []const u8, str_pos: usize) []const u8 {
    const str_len = readScalar(UOffset, buf, str_pos);
    return buf[str_pos + 4 .. str_pos + 4 + str_len];
}

pub fn FixedScalarArray(comptime T: type, comptime N: usize) type {
    return struct {
        buf: []const u8,
        pos: usize,

        pub const len: usize = N;

        pub inline fn at(self: @This(), index: usize) T {
            std.debug.assert(index < N);
            return readScalar(T, self.buf, self.pos + index * @sizeOf(T));
        }

        pub inline fn toArray(self: @This()) [N]T {
            var out: [N]T = undefined;
            for (0..N) |i| out[i] = self.at(i);
            return out;
        }

        pub inline fn asBytes(self: @This()) *const [N]u8 {
            comptime {
                if (T != u8) @compileError("asBytes is only valid for FixedScalarArray(u8, N)");
            }
            return self.buf[self.pos..][0..N];
        }
    };
}

pub fn FixedStructArray(comptime T: type, comptime N: usize) type {
    return struct {
        buf: []const u8,
        pos: usize,

        pub const len: usize = N;

        pub inline fn at(self: @This(), index: usize) T {
            std.debug.assert(index < N);
            return .{ ._buf = self.buf, ._pos = self.pos + index * T.byte_size };
        }
    };
}

pub fn ScalarVector(comptime T: type) type {
    return struct {
        buf: []const u8,
        data_pos: usize,
        len: usize,

        pub inline fn at(self: @This(), index: usize) T {
            std.debug.assert(index < self.len);
            return readScalar(T, self.buf, self.data_pos + index * @sizeOf(T));
        }
    };
}

pub const StringVector = struct {
    buf: []const u8,
    data_pos: usize,
    len: usize,

    pub inline fn at(self: StringVector, index: usize) []const u8 {
        std.debug.assert(index < self.len);
        const elem_pos = self.data_pos + index * @sizeOf(UOffset);
        const str_pos = elem_pos + readScalar(UOffset, self.buf, elem_pos);
        return readStringAt(self.buf, str_pos);
    }
};

pub fn TableVector(comptime T: type) type {
    return struct {
        buf: []const u8,
        data_pos: usize,
        len: usize,

        pub inline fn at(self: @This(), index: usize) T {
            std.debug.assert(index < self.len);
            const elem_pos = self.data_pos + index * @sizeOf(UOffset);
            const tbl_pos = elem_pos + readScalar(UOffset, self.buf, elem_pos);
            return .{ ._table = .{ .buf = self.buf, .pos = tbl_pos } };
        }
    };
}

pub fn StructVector(comptime T: type) type {
    return struct {
        buf: []const u8,
        data_pos: usize,
        len: usize,

        pub inline fn at(self: @This(), index: usize) T {
            std.debug.assert(index < self.len);
            return .{ ._buf = self.buf, ._pos = self.data_pos + index * T.byte_size };
        }
    };
}

pub fn UnionVector(comptime UnionT: type, comptime TagT: type) type {
    return struct {
        buf: []const u8,
        types_data_pos: usize,
        values_data_pos: usize,
        len: usize,

        pub inline fn typeAt(self: @This(), index: usize) TagT {
            std.debug.assert(index < self.len);
            return readScalar(TagT, self.buf, self.types_data_pos + index);
        }

        pub inline fn at(self: @This(), index: usize) ?UnionT {
            std.debug.assert(index < self.len);
            const tag = self.typeAt(index);
            if (tag == .NONE) return null;
            const elem_pos = self.values_data_pos + index * @sizeOf(UOffset);
            const target_pos = elem_pos + readScalar(UOffset, self.buf, elem_pos);
            const uinfo = @typeInfo(UnionT).@"union";
            inline for (uinfo.field_names, uinfo.field_types) |name, FieldT| {
                if (tag == @field(TagT, name)) {
                    if (FieldT == []const u8) {
                        return @unionInit(UnionT, name, readStringAt(self.buf, target_pos));
                    } else if (@hasField(FieldT, "_table")) {
                        return @unionInit(UnionT, name, .{ ._table = .{ .buf = self.buf, .pos = target_pos } });
                    } else if (@hasField(FieldT, "_buf")) {
                        return @unionInit(UnionT, name, .{ ._buf = self.buf, ._pos = target_pos });
                    } else {
                        @compileError("unsupported union variant type: " ++ @typeName(FieldT));
                    }
                }
            }
            return null;
        }
    };
}

pub const Table = struct {
    buf: []const u8,
    pos: usize,

    pub inline fn root(buf: []const u8) Table {
        return .{ .buf = buf, .pos = readScalar(UOffset, buf, 0) };
    }

    pub inline fn rootSizePrefixed(buf: []const u8) Table {
        const payload = buf[4..];
        return .{ .buf = payload, .pos = readScalar(UOffset, payload, 0) };
    }

    pub inline fn fileIdentifier(buf: []const u8) ?*const [4]u8 {
        if (buf.len < 8) return null;
        return buf[4..8];
    }

    pub inline fn vtablePos(self: Table) usize {
        const soff = readScalar(SOffset, self.buf, self.pos);
        return @intCast(@as(i64, @intCast(self.pos)) - @as(i64, soff));
    }

    pub inline fn fieldOffset(self: Table, comptime id: u16) VOffset {
        const vt = self.vtablePos();
        const vt_len = readScalar(VOffset, self.buf, vt);
        const slot = voffsetFor(id);
        if (slot < vt_len) {
            return readScalar(VOffset, self.buf, vt + slot);
        }
        return 0;
    }

    pub inline fn getOffsetTarget(self: Table, comptime id: u16) ?usize {
        const off = self.fieldOffset(id);
        if (off == 0) return null;
        const field_pos = self.pos + off;
        return field_pos + readScalar(UOffset, self.buf, field_pos);
    }

    pub inline fn getScalar(self: Table, comptime T: type, comptime id: u16, default: T) T {
        const off = self.fieldOffset(id);
        if (off == 0) return default;
        return readScalar(T, self.buf, self.pos + off);
    }

    pub inline fn getOptionalScalar(self: Table, comptime T: type, comptime id: u16) ?T {
        const off = self.fieldOffset(id);
        if (off == 0) return null;
        return readScalar(T, self.buf, self.pos + off);
    }

    pub inline fn getString(self: Table, comptime id: u16) ?[]const u8 {
        const str_pos = self.getOffsetTarget(id) orelse return null;
        return readStringAt(self.buf, str_pos);
    }

    pub inline fn getTable(self: Table, comptime id: u16) ?Table {
        const tbl_pos = self.getOffsetTarget(id) orelse return null;
        return .{ .buf = self.buf, .pos = tbl_pos };
    }

    pub inline fn getStruct(self: Table, comptime T: type, comptime id: u16) ?T {
        const off = self.fieldOffset(id);
        if (off == 0) return null;
        return .{ ._buf = self.buf, ._pos = self.pos + off };
    }

    pub inline fn getUnionVector(self: Table, comptime UnionT: type, comptime TagT: type, comptime type_id: u16) ?UnionVector(UnionT, TagT) {
        const types = self.getScalarVector(TagT, type_id) orelse return null;
        const vec_pos = self.getOffsetTarget(type_id + 1) orelse return null;
        const len = readScalar(UOffset, self.buf, vec_pos);
        return .{
            .buf = self.buf,
            .types_data_pos = types.data_pos,
            .values_data_pos = vec_pos + 4,
            .len = @min(types.len, len),
        };
    }

    pub inline fn getBytes(self: Table, comptime id: u16) ?[]const u8 {
        const vec_pos = self.getOffsetTarget(id) orelse return null;
        const len = readScalar(UOffset, self.buf, vec_pos);
        return self.buf[vec_pos + 4 .. vec_pos + 4 + len];
    }

    pub inline fn getScalarVector(self: Table, comptime T: type, comptime id: u16) ?ScalarVector(T) {
        const vec_pos = self.getOffsetTarget(id) orelse return null;
        const len = readScalar(UOffset, self.buf, vec_pos);
        return .{ .buf = self.buf, .data_pos = vec_pos + 4, .len = len };
    }

    pub inline fn getStringVector(self: Table, comptime id: u16) ?StringVector {
        const vec_pos = self.getOffsetTarget(id) orelse return null;
        const len = readScalar(UOffset, self.buf, vec_pos);
        return .{ .buf = self.buf, .data_pos = vec_pos + 4, .len = len };
    }

    pub inline fn getTableVector(self: Table, comptime T: type, comptime id: u16) ?TableVector(T) {
        const vec_pos = self.getOffsetTarget(id) orelse return null;
        const len = readScalar(UOffset, self.buf, vec_pos);
        return .{ .buf = self.buf, .data_pos = vec_pos + 4, .len = len };
    }

    pub inline fn getStructVector(self: Table, comptime T: type, comptime id: u16) ?StructVector(T) {
        const vec_pos = self.getOffsetTarget(id) orelse return null;
        const len = readScalar(UOffset, self.buf, vec_pos);
        return .{ .buf = self.buf, .data_pos = vec_pos + 4, .len = len };
    }
};

pub const VerifiedTable = struct {
    table_pos: usize,
    vtable_pos: usize,
    vtable_size: VOffset,
    object_size: VOffset,
};

pub const Verifier = struct {
    buf: []const u8,
    depth: u32 = 0,
    max_depth: u32 = 64,
    tables_checked: usize = 0,
    max_tables: usize = 1_000_000,
    check_alignment: bool = true,

    pub fn init(buf: []const u8) Verifier {
        return .{ .buf = buf };
    }

    pub fn verifyRange(self: *const Verifier, pos: usize, size: usize, align_bytes: usize) VerifyError!void {
        if (self.check_alignment and align_bytes > 1 and (pos & (align_bytes - 1)) != 0) {
            return error.Unaligned;
        }
        const end = std.math.add(usize, pos, size) catch return error.OutOfBounds;
        if (end > self.buf.len) return error.OutOfBounds;
    }

    pub fn verifyRoot(self: *Verifier, expected_id: ?*const [4]u8) VerifyError!usize {
        if (expected_id) |id| {
            try self.verifyRange(0, 8, 4);
            if (!std.mem.eql(u8, self.buf[4..8], id)) return error.InvalidFileIdentifier;
        } else {
            try self.verifyRange(0, 4, 4);
        }
        return readScalar(UOffset, self.buf, 0);
    }

    pub fn verifyTableHeader(self: *Verifier, table_pos: usize) VerifyError!VerifiedTable {
        if (self.depth >= self.max_depth) return error.RecursionDepth;
        if (self.tables_checked >= self.max_tables) return error.TooManyTables;
        self.tables_checked += 1;

        try self.verifyRange(table_pos, 4, 4);
        const soff = readScalar(SOffset, self.buf, table_pos);
        const vt_i64 = @as(i64, @intCast(table_pos)) - @as(i64, soff);
        if (vt_i64 < 0) return error.InvalidVTable;
        const vt_pos: usize = @intCast(vt_i64);

        try self.verifyRange(vt_pos, 4, 2);
        const vt_size = readScalar(VOffset, self.buf, vt_pos);
        const obj_size = readScalar(VOffset, self.buf, vt_pos + 2);
        if (vt_size < 4 or (vt_size & 1) != 0) return error.InvalidVTable;
        if (obj_size < 4) return error.InvalidVTable;

        try self.verifyRange(vt_pos, vt_size, 2);
        try self.verifyRange(table_pos, obj_size, 1);

        return .{
            .table_pos = table_pos,
            .vtable_pos = vt_pos,
            .vtable_size = vt_size,
            .object_size = obj_size,
        };
    }

    pub fn fieldPos(self: *const Verifier, vt: VerifiedTable, comptime id: u16, size: usize, align_bytes: usize) VerifyError!?usize {
        const slot = voffsetFor(id);
        if (slot + 2 > vt.vtable_size) return null;
        const off = readScalar(VOffset, self.buf, vt.vtable_pos + slot);
        if (off == 0) return null;
        const field_end = std.math.add(usize, off, size) catch return error.InvalidVTable;
        if (field_end > vt.object_size) return error.InvalidVTable;
        const pos = vt.table_pos + off;
        try self.verifyRange(pos, size, align_bytes);
        return pos;
    }

    pub fn verifyScalar(self: *const Verifier, vt: VerifiedTable, comptime id: u16, comptime T: type, required: bool) VerifyError!void {
        const pos = try self.fieldPos(vt, id, @sizeOf(T), @alignOf(T));
        if (pos == null and required) return error.MissingRequiredField;
    }

    pub fn verifyStruct(self: *const Verifier, vt: VerifiedTable, comptime id: u16, size: usize, align_bytes: usize, required: bool) VerifyError!void {
        const pos = try self.fieldPos(vt, id, size, align_bytes);
        if (pos == null and required) return error.MissingRequiredField;
    }

    pub fn verifyUnionStruct(self: *const Verifier, vt: VerifiedTable, comptime id: u16, size: usize, align_bytes: usize, required: bool) VerifyError!void {
        const pos = try self.fieldPos(vt, id, 4, 4) orelse {
            if (required) return error.MissingRequiredField;
            return;
        };
        const rel = readScalar(UOffset, self.buf, pos);
        const target = std.math.add(usize, pos, rel) catch return error.OutOfBounds;
        try self.verifyRange(target, size, align_bytes);
    }

    pub fn verifyStringAt(self: *const Verifier, field_pos: usize) VerifyError!void {
        const rel = readScalar(UOffset, self.buf, field_pos);
        const str_pos = std.math.add(usize, field_pos, rel) catch return error.OutOfBounds;
        try self.verifyRange(str_pos, 4, 4);
        const len = readScalar(UOffset, self.buf, str_pos);
        const len_plus_nul = std.math.add(usize, len, 1) catch return error.OutOfBounds;
        const total = std.math.add(usize, 4, len_plus_nul) catch return error.OutOfBounds;
        try self.verifyRange(str_pos, total, 1);
        if (self.buf[str_pos + 4 + len] != 0) return error.InvalidString;
    }

    pub fn verifyString(self: *const Verifier, vt: VerifiedTable, comptime id: u16, required: bool) VerifyError!void {
        const pos = try self.fieldPos(vt, id, 4, 4) orelse {
            if (required) return error.MissingRequiredField;
            return;
        };
        try self.verifyStringAt(pos);
    }

    pub fn verifyScalarVector(self: *const Verifier, vt: VerifiedTable, comptime id: u16, elem_size: usize, elem_align: usize, required: bool) VerifyError!void {
        const pos = try self.fieldPos(vt, id, 4, 4) orelse {
            if (required) return error.MissingRequiredField;
            return;
        };
        const rel = readScalar(UOffset, self.buf, pos);
        const vec_pos = std.math.add(usize, pos, rel) catch return error.OutOfBounds;
        try self.verifyRange(vec_pos, 4, 4);
        const len = readScalar(UOffset, self.buf, vec_pos);
        const byte_len = std.math.mul(usize, len, elem_size) catch return error.OutOfBounds;
        try self.verifyRange(vec_pos + 4, byte_len, elem_align);
    }

    pub fn verifyStringVector(self: *const Verifier, vt: VerifiedTable, comptime id: u16, required: bool) VerifyError!void {
        const pos = try self.fieldPos(vt, id, 4, 4) orelse {
            if (required) return error.MissingRequiredField;
            return;
        };
        const rel = readScalar(UOffset, self.buf, pos);
        const vec_pos = std.math.add(usize, pos, rel) catch return error.OutOfBounds;
        try self.verifyRange(vec_pos, 4, 4);
        const len = readScalar(UOffset, self.buf, vec_pos);
        const byte_len = std.math.mul(usize, len, 4) catch return error.OutOfBounds;
        try self.verifyRange(vec_pos + 4, byte_len, 4);
        for (0..len) |i| {
            try self.verifyStringAt(vec_pos + 4 + i * 4);
        }
    }

    pub fn verifyTable(self: *Verifier, vt: VerifiedTable, comptime id: u16, comptime T: type, required: bool) VerifyError!void {
        const pos = try self.fieldPos(vt, id, 4, 4) orelse {
            if (required) return error.MissingRequiredField;
            return;
        };
        const rel = readScalar(UOffset, self.buf, pos);
        const child_pos = std.math.add(usize, pos, rel) catch return error.OutOfBounds;
        self.depth += 1;
        defer self.depth -= 1;
        try T.verify(self, child_pos);
    }

    pub fn verifyTableVector(self: *Verifier, vt: VerifiedTable, comptime id: u16, comptime T: type, required: bool) VerifyError!void {
        const pos = try self.fieldPos(vt, id, 4, 4) orelse {
            if (required) return error.MissingRequiredField;
            return;
        };
        const rel = readScalar(UOffset, self.buf, pos);
        const vec_pos = std.math.add(usize, pos, rel) catch return error.OutOfBounds;
        try self.verifyRange(vec_pos, 4, 4);
        const len = readScalar(UOffset, self.buf, vec_pos);
        const byte_len = std.math.mul(usize, len, 4) catch return error.OutOfBounds;
        try self.verifyRange(vec_pos + 4, byte_len, 4);
        self.depth += 1;
        defer self.depth -= 1;
        for (0..len) |i| {
            const elem_pos = vec_pos + 4 + i * 4;
            const elem_rel = readScalar(UOffset, self.buf, elem_pos);
            const child_pos = std.math.add(usize, elem_pos, elem_rel) catch return error.OutOfBounds;
            try T.verify(self, child_pos);
        }
    }

    pub fn verifyUnionVector(
        self: *Verifier,
        vt: VerifiedTable,
        comptime id: u16,
        comptime UnionT: type,
        comptime TagT: type,
        required: bool,
    ) VerifyError!void {
        const types_field = try self.fieldPos(vt, id, 4, 4);
        const vals_field = try self.fieldPos(vt, id + 1, 4, 4);
        if (types_field == null and vals_field == null) {
            if (required) return error.MissingRequiredField;
            return;
        }
        if (types_field == null or vals_field == null) return error.InvalidUnion;

        const types_rel = readScalar(UOffset, self.buf, types_field.?);
        const types_vec_pos = std.math.add(usize, types_field.?, types_rel) catch return error.OutOfBounds;
        try self.verifyRange(types_vec_pos, 4, 4);
        const types_len = readScalar(UOffset, self.buf, types_vec_pos);
        try self.verifyRange(types_vec_pos + 4, types_len, 1);

        const vals_rel = readScalar(UOffset, self.buf, vals_field.?);
        const vals_vec_pos = std.math.add(usize, vals_field.?, vals_rel) catch return error.OutOfBounds;
        try self.verifyRange(vals_vec_pos, 4, 4);
        const vals_len = readScalar(UOffset, self.buf, vals_vec_pos);
        if (types_len != vals_len) return error.InvalidUnion;
        const vals_bytes = std.math.mul(usize, vals_len, 4) catch return error.OutOfBounds;
        try self.verifyRange(vals_vec_pos + 4, vals_bytes, 4);

        self.depth += 1;
        defer self.depth -= 1;
        const uinfo = @typeInfo(UnionT).@"union";
        for (0..types_len) |i| {
            const tag: TagT = @fromBackingInt(self.buf[types_vec_pos + 4 + i]);
            if (tag == .NONE) continue;
            const elem_pos = vals_vec_pos + 4 + i * 4;
            blk: {
                inline for (uinfo.field_names, uinfo.field_types) |name, FieldT| {
                    if (tag == @field(TagT, name)) {
                        if (FieldT == []const u8) {
                            try self.verifyStringAt(elem_pos);
                        } else if (@hasDecl(FieldT, "verify")) {
                            const elem_rel = readScalar(UOffset, self.buf, elem_pos);
                            const child_pos = std.math.add(usize, elem_pos, elem_rel) catch return error.OutOfBounds;
                            try FieldT.verify(self, child_pos);
                        } else if (@hasDecl(FieldT, "byte_size")) {
                            const elem_rel = readScalar(UOffset, self.buf, elem_pos);
                            const child_pos = std.math.add(usize, elem_pos, elem_rel) catch return error.OutOfBounds;
                            try self.verifyRange(child_pos, FieldT.byte_size, FieldT.alignment);
                        } else {
                            @compileError("unsupported union variant type: " ++ @typeName(FieldT));
                        }
                        break :blk;
                    }
                }
            }
        }
    }
};

pub const Builder = struct {
    gpa: std.mem.Allocator,
    buf: []u8 = &.{},
    head: usize = 0,
    min_align: usize = 1,
    vtable_slots: std.ArrayList(u32) = .empty,
    vtables: std.ArrayList(u32) = .empty,
    table_start: u32 = 0,
    nested: bool = false,
    force_defaults: bool = false,

    pub fn init(gpa: std.mem.Allocator, initial_cap: usize) !Builder {
        const cap = if (initial_cap == 0) 0 else @max(initial_cap, 64);
        const buf: []u8 = if (cap == 0) &.{} else try gpa.alloc(u8, cap);
        return .{ .gpa = gpa, .buf = buf };
    }

    pub fn deinit(self: *Builder) void {
        if (self.buf.len > 0) self.gpa.free(self.buf);
        self.vtable_slots.deinit(self.gpa);
        self.vtables.deinit(self.gpa);
        self.* = undefined;
    }

    pub fn reset(self: *Builder) void {
        self.head = 0;
        self.min_align = 1;
        self.vtable_slots.clearRetainingCapacity();
        self.vtables.clearRetainingCapacity();
        self.table_start = 0;
        self.nested = false;
    }

    pub fn finishedBytes(self: *const Builder) []const u8 {
        return self.buf[self.buf.len - self.head ..];
    }

    fn ensureUnused(self: *Builder, needed: usize) !void {
        if (self.buf.len - self.head >= needed) return;
        var new_cap = @max(self.buf.len * 2, 64);
        while (new_cap - self.head < needed) new_cap *= 2;
        const new_buf = try self.gpa.alloc(u8, new_cap);
        const dst_start = new_cap - self.head;
        const src_start = self.buf.len - self.head;
        @memcpy(new_buf[dst_start..], self.buf[src_start..]);
        if (self.buf.len > 0) self.gpa.free(self.buf);
        self.buf = new_buf;
    }

    pub fn prep(self: *Builder, align_size: usize, additional_bytes: usize) !void {
        if (align_size > self.min_align) self.min_align = align_size;
        const pad = (~(self.head +% additional_bytes) +% 1) & (align_size - 1);
        try self.ensureUnused(pad + additional_bytes);
        if (pad > 0) {
            self.head += pad;
            @memset(self.buf[self.buf.len - self.head ..][0..pad], 0);
        }
    }

    fn pushBytesUnaligned(self: *Builder, bytes: []const u8) !void {
        try self.ensureUnused(bytes.len);
        self.head += bytes.len;
        @memcpy(self.buf[self.buf.len - self.head ..][0..bytes.len], bytes);
    }

    fn pushScalarUnaligned(self: *Builder, comptime T: type, val: T) !void {
        try self.ensureUnused(@sizeOf(T));
        self.head += @sizeOf(T);
        writeScalar(T, self.buf[self.buf.len - self.head ..][0..@sizeOf(T)], val);
    }

    fn pushUOffset(self: *Builder, target: Offset) !void {
        try self.prep(4, 0);
        try self.ensureUnused(4);
        self.head += 4;
        const rel: UOffset = @intCast(self.head - target);
        writeScalar(UOffset, self.buf[self.buf.len - self.head ..][0..4], rel);
    }

    pub fn createString(self: *Builder, s: []const u8) !Offset {
        std.debug.assert(!self.nested);
        try self.prep(4, s.len + 1);
        try self.pushScalarUnaligned(u8, 0);
        try self.pushBytesUnaligned(s);
        try self.pushScalarUnaligned(UOffset, @intCast(s.len));
        return @intCast(self.head);
    }

    /// Writes a struct out-of-line in the buffer (used when storing a struct inside a union).
    pub fn createStruct(self: *Builder, comptime PackT: type, val: PackT) !Offset {
        std.debug.assert(!self.nested);
        try self.prep(PackT.alignment, PackT.byte_size);
        var raw: [PackT.byte_size]u8 = undefined;
        val.write(&raw);
        try self.pushBytesUnaligned(&raw);
        return @intCast(self.head);
    }

    pub fn startVector(self: *Builder, elem_size: usize, count: usize, elem_align: usize) !void {
        std.debug.assert(!self.nested);
        try self.prep(4, elem_size * count);
        try self.prep(elem_align, elem_size * count);
    }

    pub fn endVector(self: *Builder, count: usize) !Offset {
        try self.pushScalarUnaligned(UOffset, @intCast(count));
        return @intCast(self.head);
    }

    pub fn createScalarVector(self: *Builder, comptime T: type, items: []const T) !Offset {
        return self.createScalarVectorAligned(T, items, @alignOf(T));
    }

    pub fn createScalarVectorAligned(self: *Builder, comptime T: type, items: []const T, force_align: usize) !Offset {
        try self.startVector(@sizeOf(T), items.len, @max(@alignOf(T), force_align));
        var i = items.len;
        while (i > 0) {
            i -= 1;
            try self.pushScalarUnaligned(T, items[i]);
        }
        return self.endVector(items.len);
    }

    pub fn createBytes(self: *Builder, bytes: []const u8) !Offset {
        return self.createBytesAligned(bytes, 1);
    }

    pub fn createBytesAligned(self: *Builder, bytes: []const u8, force_align: usize) !Offset {
        try self.startVector(1, bytes.len, @max(1, force_align));
        try self.pushBytesUnaligned(bytes);
        return self.endVector(bytes.len);
    }

    pub fn createOffsetVector(self: *Builder, offsets: []const Offset) !Offset {
        return self.createOffsetVectorAligned(offsets, 4);
    }

    pub fn createOffsetVectorAligned(self: *Builder, offsets: []const Offset, force_align: usize) !Offset {
        try self.startVector(4, offsets.len, @max(4, force_align));
        var i = offsets.len;
        while (i > 0) {
            i -= 1;
            try self.pushUOffset(offsets[i]);
        }
        return self.endVector(offsets.len);
    }

    pub fn createStructVector(self: *Builder, comptime PackT: type, items: []const PackT) !Offset {
        return self.createStructVectorAligned(PackT, items, PackT.alignment);
    }

    pub fn createStructVectorAligned(self: *Builder, comptime PackT: type, items: []const PackT, force_align: usize) !Offset {
        try self.startVector(PackT.byte_size, items.len, @max(PackT.alignment, force_align));
        var i = items.len;
        while (i > 0) {
            i -= 1;
            var raw: [PackT.byte_size]u8 = undefined;
            items[i].write(&raw);
            try self.pushBytesUnaligned(&raw);
        }
        return self.endVector(items.len);
    }

    pub fn startTable(self: *Builder, num_fields: usize) !void {
        std.debug.assert(!self.nested);
        self.nested = true;
        self.vtable_slots.clearRetainingCapacity();
        try self.vtable_slots.resize(self.gpa, num_fields);
        @memset(self.vtable_slots.items, 0);
        self.table_start = @intCast(self.head);
    }

    pub fn addScalar(self: *Builder, comptime T: type, id: u16, val: T, default: T) !void {
        if (!self.force_defaults) {
            const is_default = switch (@typeInfo(T)) {
                .float => val == default or (std.math.isNan(val) and std.math.isNan(default)),
                else => val == default,
            };
            if (is_default) return;
        }
        try self.prep(@alignOf(T), @sizeOf(T));
        try self.pushScalarUnaligned(T, val);
        self.vtable_slots.items[id] = @intCast(self.head);
    }

    pub fn addOptionalScalar(self: *Builder, comptime T: type, id: u16, val: ?T) !void {
        const v = val orelse return;
        try self.prep(@alignOf(T), @sizeOf(T));
        try self.pushScalarUnaligned(T, v);
        self.vtable_slots.items[id] = @intCast(self.head);
    }

    pub fn addOffset(self: *Builder, id: u16, off: Offset) !void {
        if (off == 0) return;
        try self.pushUOffset(off);
        self.vtable_slots.items[id] = @intCast(self.head);
    }

    pub fn addStructBytes(self: *Builder, id: u16, bytes: []const u8, align_bytes: usize) !void {
        try self.prep(align_bytes, bytes.len);
        try self.pushBytesUnaligned(bytes);
        self.vtable_slots.items[id] = @intCast(self.head);
    }

    pub fn endTable(self: *Builder) !Offset {
        std.debug.assert(self.nested);
        try self.prep(4, 4);
        try self.pushScalarUnaligned(SOffset, 0);
        const table_head: u32 = @intCast(self.head);

        var num_fields = self.vtable_slots.items.len;
        while (num_fields > 0 and self.vtable_slots.items[num_fields - 1] == 0) {
            num_fields -= 1;
        }

        const vt_size: VOffset = @intCast(4 + num_fields * 2);
        const obj_size: VOffset = @intCast(table_head - self.table_start);

        var existing_vt: ?u32 = null;
        for (self.vtables.items) |cand_head| {
            const cand_pos = self.buf.len - cand_head;
            if (readScalar(VOffset, self.buf, cand_pos) != vt_size) continue;
            if (readScalar(VOffset, self.buf, cand_pos + 2) != obj_size) continue;
            var match = true;
            for (0..num_fields) |i| {
                const expected: VOffset = if (self.vtable_slots.items[i] != 0)
                    @intCast(table_head - self.vtable_slots.items[i])
                else
                    0;
                if (readScalar(VOffset, self.buf, cand_pos + 4 + i * 2) != expected) {
                    match = false;
                    break;
                }
            }
            if (match) {
                existing_vt = cand_head;
                break;
            }
        }

        const vt_head: u32 = if (existing_vt) |ev| ev else blk: {
            try self.prep(2, vt_size);
            var i = num_fields;
            while (i > 0) {
                i -= 1;
                const entry: VOffset = if (self.vtable_slots.items[i] != 0)
                    @intCast(table_head - self.vtable_slots.items[i])
                else
                    0;
                try self.pushScalarUnaligned(VOffset, entry);
            }
            try self.pushScalarUnaligned(VOffset, obj_size);
            try self.pushScalarUnaligned(VOffset, vt_size);
            const h: u32 = @intCast(self.head);
            try self.vtables.append(self.gpa, h);
            break :blk h;
        };

        const soff: SOffset = @intCast(@as(i64, vt_head) - @as(i64, table_head));
        writeScalar(SOffset, self.buf[self.buf.len - table_head ..][0..4], soff);
        self.nested = false;
        return table_head;
    }

    pub fn finish(self: *Builder, root_off: Offset, file_id: ?*const [4]u8) !void {
        std.debug.assert(!self.nested);
        const extra: usize = if (file_id != null) 8 else 4;
        try self.prep(self.min_align, extra);
        if (file_id) |id| try self.pushBytesUnaligned(id);
        try self.pushUOffset(root_off);
    }

    pub fn finishSizePrefixed(self: *Builder, root_off: Offset, file_id: ?*const [4]u8) !void {
        try self.finish(root_off, file_id);
        try self.pushScalarUnaligned(UOffset, @intCast(self.head));
    }
};

test "builder, vtable dedup, reader, and verifier round-trip" {
    const gpa = std.testing.allocator;
    var b = try Builder.init(gpa, 128);
    defer b.deinit();

    const w1_name = try b.createString("Sword");
    try b.startTable(2);
    try b.addOffset(0, w1_name);
    try b.addScalar(i16, 1, 25, 0);
    const w1 = try b.endTable();

    const w2_name = try b.createString("Axe");
    try b.startTable(2);
    try b.addOffset(0, w2_name);
    try b.addScalar(i16, 1, 40, 0);
    const w2 = try b.endTable();

    try std.testing.expectEqual(@as(usize, 1), b.vtables.items.len);

    const weapons = try b.createOffsetVector(&.{ w1, w2 });
    const inv = try b.createBytesAligned(&.{ 1, 2, 3, 4 }, 16);
    const name = try b.createString("Orc");

    try b.startTable(5);
    try b.addOffset(0, name);
    try b.addScalar(i16, 1, 150, 100);
    try b.addOffset(2, inv);
    try b.addOffset(3, weapons);
    try b.addOptionalScalar(i32, 4, 0);
    const root_off = try b.endTable();

    try b.finish(root_off, "MONS");
    const bytes = b.finishedBytes();

    var v = Verifier.init(bytes);
    const root_pos = try v.verifyRoot("MONS");
    const vt = try v.verifyTableHeader(root_pos);
    try v.verifyString(vt, 0, true);
    try v.verifyScalar(vt, 1, i16, false);
    try v.verifyScalarVector(vt, 2, 1, 16, false);
    try v.verifyScalar(vt, 4, i32, false);

    const t = Table.root(bytes);
    try std.testing.expectEqualStrings("MONS", Table.fileIdentifier(bytes).?);
    try std.testing.expectEqualStrings("Orc", t.getString(0).?);
    try std.testing.expectEqual(@as(i16, 150), t.getScalar(i16, 1, 100));
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4 }, t.getBytes(2).?);
    try std.testing.expectEqual(@as(?i32, 0), t.getOptionalScalar(i32, 4));

    const WeaponView = struct { _table: Table };
    const wvec = t.getTableVector(WeaponView, 3).?;
    try std.testing.expectEqual(@as(usize, 2), wvec.len);
    try std.testing.expectEqualStrings("Sword", wvec.at(0)._table.getString(0).?);
    try std.testing.expectEqual(@as(i16, 25), wvec.at(0)._table.getScalar(i16, 1, 0));
    try std.testing.expectEqualStrings("Axe", wvec.at(1)._table.getString(0).?);
    try std.testing.expectEqual(@as(i16, 40), wvec.at(1)._table.getScalar(i16, 1, 0));

    var bad_v = Verifier.init(bytes[0..3]);
    try std.testing.expectError(error.OutOfBounds, bad_v.verifyRoot(null));
}

test "non-table union vector (table, struct, string) round-trip and verification" {
    const Vec2 = struct {
        _buf: []const u8,
        _pos: usize,
        pub const byte_size: usize = 8;
        pub const alignment: usize = 4;
        pub inline fn x(self: @This()) f32 {
            return readScalar(f32, self._buf, self._pos);
        }
        pub inline fn y(self: @This()) f32 {
            return readScalar(f32, self._buf, self._pos + 4);
        }
        pub const Pack = struct {
            pub const byte_size: usize = 8;
            pub const alignment: usize = 4;
            x: f32 = 0,
            y: f32 = 0,
            pub fn write(self: @This(), dst: []u8) void {
                writeScalar(f32, dst[0..], self.x);
                writeScalar(f32, dst[4..], self.y);
            }
        };
    };

    const Note = struct {
        _table: Table,
        pub fn verify(ver: *Verifier, pos: usize) VerifyError!void {
            const vt = try ver.verifyTableHeader(pos);
            try ver.verifyScalar(vt, 0, i32, false);
        }
    };

    const AnyType = enum(u8) { NONE = 0, note = 1, vec = 2, label = 3, _ };
    const Any = union(enum) { note: Note, vec: Vec2, label: []const u8 };

    var b = try Builder.init(std.testing.allocator, 128);
    defer b.deinit();

    try b.startTable(1);
    try b.addScalar(i32, 0, 77, 0);
    const note_off = try b.endTable();
    const vec_off = try b.createStruct(Vec2.Pack, .{ .x = 3.5, .y = -2.0 });
    const label_off = try b.createString("hello");

    const types_off = try b.createScalarVector(AnyType, &.{ .note, .vec, .label });
    const vals_off = try b.createOffsetVector(&.{ note_off, vec_off, label_off });

    try b.startTable(2);
    try b.addOffset(0, types_off);
    try b.addOffset(1, vals_off);
    const root_off = try b.endTable();
    try b.finish(root_off, null);

    const bytes = b.finishedBytes();
    var v = Verifier.init(bytes);
    const root_pos = try v.verifyRoot(null);
    const vt = try v.verifyTableHeader(root_pos);
    try v.verifyUnionVector(vt, 0, Any, AnyType, true);

    const t = Table.root(bytes);
    const uvec = t.getUnionVector(Any, AnyType, 0).?;
    try std.testing.expectEqual(@as(usize, 3), uvec.len);
    try std.testing.expectEqual(@as(i32, 77), uvec.at(0).?.note._table.getScalar(i32, 0, 0));
    try std.testing.expectEqual(@as(f32, 3.5), uvec.at(1).?.vec.x());
    try std.testing.expectEqual(@as(f32, -2.0), uvec.at(1).?.vec.y());
    try std.testing.expectEqualStrings("hello", uvec.at(2).?.label);
}

test "fnv hash helpers and splatArray" {
    try std.testing.expectEqual(@as(u32, 0x811c9dc5), fnv1a_32(""));
    try std.testing.expectEqual(@as(u32, 0x050c5d7e), fnv1_32("a"));
    try std.testing.expectEqual(@as(u32, 0xe40c292c), fnv1a_32("a"));
    const arr = splatArray(3, f32, 1.5);
    try std.testing.expectEqual([3]f32{ 1.5, 1.5, 1.5 }, arr);
}
