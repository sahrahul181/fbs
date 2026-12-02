const std = @import("std");
const builtin = @import("builtin");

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

pub const VerifierOpts = struct {
    max_depth: u32 = 64,
    max_tables: usize = 1_000_000,
    check_alignment: bool = true,
};

pub const JsonBytesFormat = enum {
    hex,
    array,
};

pub const JsonOpts = struct {
    pretty: bool = false,
    indent_width: u8 = 2,
    emit_defaults: bool = false,
    bytes_format: JsonBytesFormat = .hex,
    max_depth: u32 = 64,
};

pub const RpcStreaming = enum {
    none,
    client,
    server,
    bidi,
};

pub const HashAlgo = enum {
    fnv1_32,
    fnv1a_32,
    fnv1_64,
    fnv1a_64,
};

pub const FieldKind = enum {
    string,
    bytes,
    table_ref,
    struct_ref,
    vector,
    @"union",
    union_vector,
    deprecated,
    deprecated_union,
};

pub const ViewKind = enum {
    table,
    @"struct",
};

// --- Typed Offset Wrappers (zero runtime overhead, no cyclic type dependencies) ---

pub const Str = enum(Offset) {
    none = 0,
    _,
    pub const _fbs_kind = FieldKind.string;
};

pub const Bytes = enum(Offset) {
    none = 0,
    _,
    pub const _fbs_kind = FieldKind.bytes;
};

pub fn Ref(comptime T: type) type {
    return enum(Offset) {
        none = 0,
        _,
        pub const _fbs_kind = FieldKind.table_ref;
        pub const Target = T;
    };
}

pub fn StructRef(comptime S: type) type {
    return enum(Offset) {
        none = 0,
        _,
        pub const _fbs_kind = FieldKind.struct_ref;
        pub const Target = S;
    };
}

pub fn Vec(comptime ElemT: type) type {
    return enum(Offset) {
        none = 0,
        _,
        pub const _fbs_kind = FieldKind.vector;
        pub const Elem = ElemT;
    };
}

pub const Deprecated = struct {
    pub const _fbs_kind = FieldKind.deprecated;
};

pub const DeprecatedUnion = struct {
    pub const _fbs_kind = FieldKind.deprecated_union;
};

pub fn Union(comptime U: type) type {
    return struct {
        tag: u8 = 0,
        off: Offset = 0,

        pub const _fbs_kind = FieldKind.@"union";
        pub const Def = U;
        pub const none: @This() = .{};

        pub inline fn init(comptime variant: std.meta.FieldEnum(U), val: UnionVariantInput(U, variant)) @This() {
            const tag_val: u8 = @backingInt(@field(U.Tag, @tagName(variant)));
            return .{ .tag = tag_val, .off = @backingInt(val) };
        }
    };
}

pub fn UnionVec(comptime U: type) type {
    return struct {
        types: Offset = 0,
        values: Offset = 0,

        pub const _fbs_kind = FieldKind.union_vector;
        pub const Def = U;
        pub const none: @This() = .{};
    };
}

// --- Low-Level Helpers ---

inline fn ignore(_: anytype) void {}

pub inline fn voffsetFor(comptime id: u16) VOffset {
    return 4 + id * 2;
}

pub fn splatArray(comptime N: usize, comptime T: type, val: T) [N]T {
    var arr: [N]T = undefined;
    for (&arr) |*elem| elem.* = val;
    return arr;
}

fn isByteExactScalar(comptime T: type) bool {
    return T == u8 or T == i8 or T == u16 or T == i16 or
        T == u32 or T == i32 or T == u64 or T == i64 or
        T == f32 or T == f64;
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

// --- Comptime Schema Introspection ---

fn isContainer(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum", .@"opaque" => true,
        else => false,
    };
}

fn fieldKindOf(comptime T: type) ?FieldKind {
    if (isContainer(T) and @hasDecl(T, "_fbs_kind")) return T._fbs_kind;
    return null;
}

pub fn isFbsStruct(comptime T: type) bool {
    return isContainer(T) and @hasDecl(T, "_fbs") and
        @hasField(@TypeOf(T._fbs), "kind") and T._fbs.kind == .@"struct";
}

pub fn isFbsTable(comptime T: type) bool {
    return isContainer(T) and @hasDecl(T, "_fbs") and
        @hasField(@TypeOf(T._fbs), "kind") and T._fbs.kind == .table;
}

fn isTableView(comptime T: type) bool {
    return isContainer(T) and @hasDecl(T, "_fbs_view") and T._fbs_view == .table;
}

fn isStructView(comptime T: type) bool {
    return isContainer(T) and @hasDecl(T, "_fbs_view") and T._fbs_view == .@"struct";
}

fn isPlainScalarOrEnum(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .bool, .int, .float => true,
        .@"enum" => fieldKindOf(T) == null,
        else => false,
    };
}

fn fieldIndex(comptime T: type, comptime name: []const u8) usize {
    const names = @typeInfo(T).@"struct".field_names;
    inline for (names, 0..) |n, i| {
        if (std.mem.eql(u8, n, name)) return i;
    }
    @compileError("no field '" ++ name ++ "' in " ++ @typeName(T));
}

fn unionFieldType(comptime U: type, comptime name: []const u8) type {
    const uinfo = @typeInfo(U).@"union";
    inline for (uinfo.field_names, uinfo.field_types) |n, FT| {
        if (std.mem.eql(u8, n, name)) return FT;
    }
    @compileError("no union variant '" ++ name ++ "' in " ++ @typeName(U));
}

pub fn UnionVariantInput(comptime U: type, comptime variant: std.meta.FieldEnum(U)) type {
    const FieldT = unionFieldType(U, @tagName(variant));
    if (FieldT == []const u8) return Str;
    if (isTableView(FieldT)) return Ref(FieldT.Schema);
    if (isStructView(FieldT)) return StructRef(FieldT.Schema);
    @compileError("unsupported union variant type: " ++ @typeName(FieldT));
}

fn alignUp(val: usize, alignment: usize) usize {
    return (val + alignment - 1) & ~(alignment - 1);
}

fn StructLayoutType(comptime S: type) type {
    const n = @typeInfo(S).@"struct".field_names.len;
    return struct {
        offsets: [n]usize,
        byte_size: usize,
        alignment: usize,
    };
}

pub fn structLayout(comptime S: type) StructLayoutType(S) {
    return comptime blk: {
        @setEvalBranchQuota(200_000);
        const sinfo = @typeInfo(S).@"struct";
        var offsets: [sinfo.field_names.len]usize = undefined;
        var offset: usize = 0;
        var max_align: usize = 1;

        for (sinfo.field_types, 0..) |FT, i| {
            var elem_size: usize = 0;
            var elem_align: usize = 1;
            var count: usize = 1;

            const ElemT = switch (@typeInfo(FT)) {
                .array => |a| arr_blk: {
                    count = a.len;
                    break :arr_blk a.child;
                },
                else => FT,
            };

            if (isFbsStruct(ElemT)) {
                const sub = structLayout(ElemT);
                elem_size = sub.byte_size;
                elem_align = sub.alignment;
            } else if (isPlainScalarOrEnum(ElemT)) {
                elem_size = @sizeOf(ElemT);
                elem_align = @alignOf(ElemT);
            } else {
                @compileError("invalid FlatBuffers struct field type: " ++ @typeName(FT));
            }

            offset = alignUp(offset, elem_align);
            offsets[i] = offset;
            offset += elem_size * count;
            if (elem_align > max_align) max_align = elem_align;
        }

        if (@hasDecl(S, "_fbs") and @hasField(@TypeOf(S._fbs), "force_align")) {
            if (S._fbs.force_align > max_align) max_align = S._fbs.force_align;
        }

        break :blk .{
            .offsets = offsets,
            .byte_size = alignUp(offset, max_align),
            .alignment = max_align,
        };
    };
}

fn TableLayoutType(comptime T: type) type {
    const n = @typeInfo(T).@"struct".field_names.len;
    return struct {
        slots: [n]u16,
        total_slots: usize,
    };
}

pub fn tableLayout(comptime T: type) TableLayoutType(T) {
    return comptime blk: {
        @setEvalBranchQuota(200_000);
        const sinfo = @typeInfo(T).@"struct";
        var slots: [sinfo.field_names.len]u16 = undefined;
        var next_id: u16 = 0;
        var max_slot: usize = 0;

        for (sinfo.field_names, sinfo.field_types, 0..) |fname, FT, i| {
            const fk = fieldKindOf(FT);
            const is_union = fk == .@"union" or fk == .union_vector or fk == .deprecated_union;
            var slot: u16 = next_id;

            if (@hasDecl(T, "_fbs") and @hasField(@TypeOf(T._fbs), "ids")) {
                const IdsT = @TypeOf(T._fbs.ids);
                if (@hasField(IdsT, fname)) {
                    const eid: u16 = @field(T._fbs.ids, fname);
                    slot = if (is_union) eid - 1 else eid;
                }
            }

            slots[i] = slot;
            const used: u16 = if (is_union) 2 else 1;
            next_id = slot + used;
            if (next_id > max_slot) max_slot = next_id;
        }

        break :blk .{ .slots = slots, .total_slots = max_slot };
    };
}

fn isFieldRequired(comptime T: type, comptime fname: []const u8) bool {
    return comptime blk: {
        if (!@hasDecl(T, "_fbs") or !@hasField(@TypeOf(T._fbs), "required")) break :blk false;
        for (T._fbs.required) |req| {
            if (std.mem.eql(u8, @tagName(req), fname)) break :blk true;
        }
        break :blk false;
    };
}

pub fn fieldForceAlign(comptime T: type, comptime fname: []const u8) usize {
    return comptime blk: {
        if (!@hasDecl(T, "_fbs") or !@hasField(@TypeOf(T._fbs), "force_align")) break :blk 1;
        const FaT = @TypeOf(T._fbs.force_align);
        if (@hasField(FaT, fname)) break :blk @field(T._fbs.force_align, fname);
        break :blk 1;
    };
}

pub fn tableFileIdentifier(comptime T: type) ?*const [4]u8 {
    return comptime blk: {
        if (isContainer(T) and @hasDecl(T, "_fbs") and @hasField(@TypeOf(T._fbs), "file_identifier")) {
            break :blk T._fbs.file_identifier;
        }
        break :blk null;
    };
}

fn NestedTableType(comptime T: type, comptime field: std.meta.FieldEnum(T)) type {
    comptime {
        if (!@hasDecl(T, "_fbs") or !@hasField(@TypeOf(T._fbs), "nested") or
            !@hasField(@TypeOf(T._fbs.nested), @tagName(field)))
        {
            @compileError("field '" ++ @tagName(field) ++ "' in " ++ @typeName(T) ++ " has no nested_flatbuffer attribute");
        }
        return @field(T._fbs.nested, @tagName(field));
    }
}

pub fn HashReturnType(comptime T: type, comptime field: std.meta.FieldEnum(T)) type {
    comptime {
        if (!@hasDecl(T, "_fbs") or !@hasField(@TypeOf(T._fbs), "hash") or
            !@hasField(@TypeOf(T._fbs.hash), @tagName(field)))
        {
            @compileError("field '" ++ @tagName(field) ++ "' in " ++ @typeName(T) ++ " has no hash attribute");
        }
        const algo: HashAlgo = @field(T._fbs.hash, @tagName(field));
        return switch (algo) {
            .fnv1_32, .fnv1a_32 => u32,
            .fnv1_64, .fnv1a_64 => u64,
        };
    }
}

pub fn hashField(comptime T: type, comptime field: std.meta.FieldEnum(T), bytes: []const u8) HashReturnType(T, field) {
    const algo: HashAlgo = comptime @field(T._fbs.hash, @tagName(field));
    return switch (algo) {
        .fnv1_32 => fnv1_32(bytes),
        .fnv1a_32 => fnv1a_32(bytes),
        .fnv1_64 => fnv1_64(bytes),
        .fnv1a_64 => fnv1a_64(bytes),
    };
}

// --- Zero-Copy Views & Vectors ---

fn VecIterator(comptime VecT: type, comptime ItemT: type) type {
    return struct {
        vec: VecT,
        idx: usize = 0,

        pub inline fn next(self: *@This()) ?ItemT {
            if (self.idx >= self.vec.len) return null;
            const item = self.vec.at(self.idx);
            self.idx += 1;
            return item;
        }
    };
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

pub fn FixedStructArray(comptime S: type, comptime N: usize) type {
    const layout = comptime structLayout(S);
    return struct {
        buf: []const u8,
        pos: usize,

        pub const len: usize = N;

        pub inline fn at(self: @This(), index: usize) StructView(S) {
            std.debug.assert(index < N);
            return .{ ._buf = self.buf, ._pos = self.pos + index * layout.byte_size };
        }
    };
}

pub fn ScalarVector(comptime T: type) type {
    return struct {
        buf: []const u8,
        data_pos: usize,
        len: usize,

        pub inline fn isEmpty(self: @This()) bool {
            return self.len == 0;
        }

        pub inline fn at(self: @This(), index: usize) T {
            std.debug.assert(index < self.len);
            return readScalar(T, self.buf, self.data_pos + index * @sizeOf(T));
        }

        pub inline fn first(self: @This()) ?T {
            return if (self.len == 0) null else self.at(0);
        }

        pub inline fn last(self: @This()) ?T {
            return if (self.len == 0) null else self.at(self.len - 1);
        }

        pub inline fn iterator(self: @This()) VecIterator(@This(), T) {
            return .{ .vec = self };
        }

        /// Zero-copy slice view on little-endian hosts for byte-exact numeric scalars.
        pub inline fn asSlice(self: @This()) []align(1) const T {
            comptime {
                if (builtin.cpu.arch.endian() != .little or !isByteExactScalar(T)) {
                    @compileError("asSlice requires little-endian host and byte-exact scalar type");
                }
            }
            const bytes = self.buf[self.data_pos .. self.data_pos + self.len * @sizeOf(T)];
            return @as([*]align(1) const T, @ptrCast(bytes.ptr))[0..self.len];
        }
    };
}

pub const StringVector = struct {
    buf: []const u8,
    data_pos: usize,
    len: usize,

    pub inline fn isEmpty(self: StringVector) bool {
        return self.len == 0;
    }

    pub inline fn at(self: StringVector, index: usize) []const u8 {
        std.debug.assert(index < self.len);
        const elem_pos = self.data_pos + index * @sizeOf(UOffset);
        const str_pos = elem_pos + readScalar(UOffset, self.buf, elem_pos);
        return readStringAt(self.buf, str_pos);
    }

    pub inline fn first(self: StringVector) ?[]const u8 {
        return if (self.len == 0) null else self.at(0);
    }

    pub inline fn last(self: StringVector) ?[]const u8 {
        return if (self.len == 0) null else self.at(self.len - 1);
    }

    pub inline fn iterator(self: StringVector) VecIterator(StringVector, []const u8) {
        return .{ .vec = self };
    }
};

pub fn TableVector(comptime T: type) type {
    return struct {
        buf: []const u8,
        data_pos: usize,
        len: usize,

        pub inline fn isEmpty(self: @This()) bool {
            return self.len == 0;
        }

        pub inline fn at(self: @This(), index: usize) View(T) {
            std.debug.assert(index < self.len);
            const elem_pos = self.data_pos + index * @sizeOf(UOffset);
            const tbl_pos = elem_pos + readScalar(UOffset, self.buf, elem_pos);
            return .{ ._table = .{ .buf = self.buf, .pos = tbl_pos } };
        }

        pub inline fn first(self: @This()) ?View(T) {
            return if (self.len == 0) null else self.at(0);
        }

        pub inline fn last(self: @This()) ?View(T) {
            return if (self.len == 0) null else self.at(self.len - 1);
        }

        pub inline fn iterator(self: @This()) VecIterator(@This(), View(T)) {
            return .{ .vec = self };
        }
    };
}

pub fn StructVector(comptime S: type) type {
    const layout = comptime structLayout(S);
    return struct {
        buf: []const u8,
        data_pos: usize,
        len: usize,

        pub inline fn isEmpty(self: @This()) bool {
            return self.len == 0;
        }

        pub inline fn at(self: @This(), index: usize) StructView(S) {
            std.debug.assert(index < self.len);
            return .{ ._buf = self.buf, ._pos = self.data_pos + index * layout.byte_size };
        }

        pub inline fn first(self: @This()) ?StructView(S) {
            return if (self.len == 0) null else self.at(0);
        }

        pub inline fn last(self: @This()) ?StructView(S) {
            return if (self.len == 0) null else self.at(self.len - 1);
        }

        pub inline fn iterator(self: @This()) VecIterator(@This(), StructView(S)) {
            return .{ .vec = self };
        }
    };
}

pub fn UnionVector(comptime U: type) type {
    return struct {
        buf: []const u8,
        types_data_pos: usize,
        values_data_pos: usize,
        len: usize,

        pub inline fn isEmpty(self: @This()) bool {
            return self.len == 0;
        }

        pub inline fn typeAt(self: @This(), index: usize) U.Tag {
            std.debug.assert(index < self.len);
            return readScalar(U.Tag, self.buf, self.types_data_pos + index);
        }

        pub inline fn at(self: @This(), index: usize) ?U {
            std.debug.assert(index < self.len);
            const tag = self.typeAt(index);
            if (tag == .NONE) return null;
            const elem_pos = self.values_data_pos + index * @sizeOf(UOffset);
            const target_pos = elem_pos + readScalar(UOffset, self.buf, elem_pos);
            const uinfo = @typeInfo(U).@"union";
            inline for (uinfo.field_names, uinfo.field_types) |name, FieldT| {
                if (tag == @field(U.Tag, name)) {
                    if (FieldT == []const u8) {
                        return @unionInit(U, name, readStringAt(self.buf, target_pos));
                    } else if (comptime isTableView(FieldT)) {
                        return @unionInit(U, name, .{ ._table = .{ .buf = self.buf, .pos = target_pos } });
                    } else if (comptime isStructView(FieldT)) {
                        return @unionInit(U, name, .{ ._buf = self.buf, ._pos = target_pos });
                    } else {
                        @compileError("unsupported union variant type: " ++ @typeName(FieldT));
                    }
                }
            }
            return null;
        }

        pub inline fn iterator(self: @This()) VecIterator(@This(), ?U) {
            return .{ .vec = self };
        }
    };
}

pub fn StructFieldView(comptime S: type, comptime field: std.meta.FieldEnum(S)) type {
    const idx = comptime fieldIndex(S, @tagName(field));
    const FT = @typeInfo(S).@"struct".field_types[idx];
    return switch (@typeInfo(FT)) {
        .array => |a| if (isFbsStruct(a.child)) FixedStructArray(a.child, a.len) else FixedScalarArray(a.child, a.len),
        else => if (isFbsStruct(FT)) StructView(FT) else FT,
    };
}

pub fn StructFieldType(comptime S: type, comptime field: std.meta.FieldEnum(S)) type {
    const idx = comptime fieldIndex(S, @tagName(field));
    return @typeInfo(S).@"struct".field_types[idx];
}

pub fn StructView(comptime S: type) type {
    return struct {
        _buf: []const u8,
        _pos: usize,

        pub const _fbs_view = ViewKind.@"struct";
        pub const Schema = S;
        pub const byte_size: usize = structLayout(S).byte_size;
        pub const alignment: usize = structLayout(S).alignment;

        pub inline fn get(self: @This(), comptime field: std.meta.FieldEnum(S)) StructFieldView(S, field) {
            const idx = comptime fieldIndex(S, @tagName(field));
            const off = comptime structLayout(S).offsets[idx];
            const FT = @typeInfo(S).@"struct".field_types[idx];
            return switch (@typeInfo(FT)) {
                .array => .{ .buf = self._buf, .pos = self._pos + off },
                else => if (comptime isFbsStruct(FT))
                    .{ ._buf = self._buf, ._pos = self._pos + off }
                else
                    readScalar(FT, self._buf, self._pos + off),
            };
        }

        pub fn unpack(self: @This()) S {
            var out: S = .{};
            const sinfo = @typeInfo(S).@"struct";
            const layout = comptime structLayout(S);
            inline for (sinfo.field_names, sinfo.field_types, 0..) |fname, FT, i| {
                const off = layout.offsets[i];
                switch (@typeInfo(FT)) {
                    .array => |a| {
                        var arr: FT = undefined;
                        if (comptime isFbsStruct(a.child)) {
                            const sub_size = comptime structLayout(a.child).byte_size;
                            for (0..a.len) |j| {
                                const sv: StructView(a.child) = .{ ._buf = self._buf, ._pos = self._pos + off + j * sub_size };
                                arr[j] = sv.unpack();
                            }
                        } else {
                            for (0..a.len) |j| {
                                arr[j] = readScalar(a.child, self._buf, self._pos + off + j * @sizeOf(a.child));
                            }
                        }
                        @field(out, fname) = arr;
                    },
                    else => {
                        if (comptime isFbsStruct(FT)) {
                            const sv: StructView(FT) = .{ ._buf = self._buf, ._pos = self._pos + off };
                            @field(out, fname) = sv.unpack();
                        } else {
                            @field(out, fname) = readScalar(FT, self._buf, self._pos + off);
                        }
                    },
                }
            }
            return out;
        }
    };
}

pub fn MutStructView(comptime S: type) type {
    return struct {
        _buf: []u8,
        _pos: usize,

        pub const Schema = S;
        pub const byte_size: usize = structLayout(S).byte_size;
        pub const alignment: usize = structLayout(S).alignment;

        pub inline fn asView(self: @This()) StructView(S) {
            return .{ ._buf = self._buf, ._pos = self._pos };
        }

        pub inline fn get(self: @This(), comptime field: std.meta.FieldEnum(S)) StructFieldView(S, field) {
            return self.asView().get(field);
        }

        pub inline fn set(self: @This(), comptime field: std.meta.FieldEnum(S), val: StructFieldType(S, field)) void {
            const idx = comptime fieldIndex(S, @tagName(field));
            const off = comptime structLayout(S).offsets[idx];
            const FT = @typeInfo(S).@"struct".field_types[idx];
            switch (@typeInfo(FT)) {
                .array => |a| {
                    if (comptime isFbsStruct(a.child)) {
                        const sub_size = comptime structLayout(a.child).byte_size;
                        for (val, 0..) |elem, j| {
                            writeStruct(a.child, elem, self._buf[self._pos + off + j * sub_size ..][0..sub_size]);
                        }
                    } else {
                        for (val, 0..) |elem, j| {
                            writeScalar(a.child, self._buf[self._pos + off + j * @sizeOf(a.child) ..], elem);
                        }
                    }
                },
                else => {
                    if (comptime isFbsStruct(FT)) {
                        const sub_size = comptime structLayout(FT).byte_size;
                        writeStruct(FT, val, self._buf[self._pos + off ..][0..sub_size]);
                    } else {
                        writeScalar(FT, self._buf[self._pos + off ..], val);
                    }
                },
            }
        }
    };
}

pub fn writeStruct(comptime S: type, val: S, dst: []u8) void {
    const layout = comptime structLayout(S);
    const sinfo = @typeInfo(S).@"struct";
    @memset(dst[0..layout.byte_size], 0);
    if (comptime sinfo.field_names.len == 0) {
        ignore(val);
        return;
    }
    inline for (sinfo.field_names, sinfo.field_types, 0..) |fname, FT, i| {
        const off = layout.offsets[i];
        const fval = @field(val, fname);
        switch (@typeInfo(FT)) {
            .array => |a| {
                if (comptime isFbsStruct(a.child)) {
                    const sub_size = comptime structLayout(a.child).byte_size;
                    for (fval, 0..) |elem, j| {
                        writeStruct(a.child, elem, dst[off + j * sub_size ..][0..sub_size]);
                    }
                } else {
                    for (fval, 0..) |elem, j| {
                        writeScalar(a.child, dst[off + j * @sizeOf(a.child) ..], elem);
                    }
                }
            },
            else => {
                if (comptime isFbsStruct(FT)) {
                    const sub_size = comptime structLayout(FT).byte_size;
                    writeStruct(FT, fval, dst[off..][0..sub_size]);
                } else {
                    writeScalar(FT, dst[off..], fval);
                }
            },
        }
    }
}

pub fn TableFieldView(comptime T: type, comptime field: std.meta.FieldEnum(T)) type {
    const idx = comptime fieldIndex(T, @tagName(field));
    const FT = @typeInfo(T).@"struct".field_types[idx];
    if (fieldKindOf(FT)) |fk| {
        return switch (fk) {
            .string, .bytes => ?[]const u8,
            .table_ref => ?View(FT.Target),
            .vector => blk: {
                const E = FT.Elem;
                if (E == Str) break :blk ?StringVector;
                if (isFbsTable(E)) break :blk ?TableVector(E);
                if (isFbsStruct(E)) break :blk ?StructVector(E);
                break :blk ?ScalarVector(E);
            },
            .@"union" => ?FT.Def,
            .union_vector => ?UnionVector(FT.Def),
            .deprecated, .deprecated_union => @compileError("cannot read deprecated field '" ++ @tagName(field) ++ "'"),
            .struct_ref => @compileError("StructRef is only valid for union inputs"),
        };
    }
    return switch (@typeInfo(FT)) {
        .optional => |opt| if (isFbsStruct(opt.child)) ?StructView(opt.child) else FT,
        else => FT,
    };
}

pub fn MutFieldInput(comptime T: type, comptime field: std.meta.FieldEnum(T)) type {
    const idx = comptime fieldIndex(T, @tagName(field));
    const FT = @typeInfo(T).@"struct".field_types[idx];
    if (fieldKindOf(FT) != null) {
        @compileError("field '" ++ @tagName(field) ++ "' is an offset/reference and cannot be mutated via set()");
    }
    return switch (@typeInfo(FT)) {
        .optional => |opt| opt.child,
        else => FT,
    };
}

pub fn UnionTypeView(comptime T: type, comptime field: std.meta.FieldEnum(T)) type {
    const idx = comptime fieldIndex(T, @tagName(field));
    const FT = @typeInfo(T).@"struct".field_types[idx];
    return switch (fieldKindOf(FT) orelse @compileError("not a union field")) {
        .@"union" => FT.Def.Tag,
        .union_vector => ?ScalarVector(FT.Def.Tag),
        else => @compileError("not a union field"),
    };
}

pub fn View(comptime T: type) type {
    return struct {
        _table: Table,

        pub const _fbs_view = ViewKind.table;
        pub const Schema = T;

        pub inline fn hasField(self: @This(), comptime field: std.meta.FieldEnum(T)) bool {
            const idx = comptime fieldIndex(T, @tagName(field));
            const slot = comptime tableLayout(T).slots[idx];
            return self._table.fieldOffset(slot) != 0;
        }

        pub inline fn get(self: @This(), comptime field: std.meta.FieldEnum(T)) TableFieldView(T, field) {
            const idx = comptime fieldIndex(T, @tagName(field));
            const slot = comptime tableLayout(T).slots[idx];
            const FT = @typeInfo(T).@"struct".field_types[idx];

            if (comptime fieldKindOf(FT)) |fk| {
                return switch (fk) {
                    .string => self._table.getString(slot),
                    .bytes => self._table.getBytes(slot),
                    .table_ref => blk: {
                        const t = self._table.getTable(slot) orelse break :blk null;
                        break :blk .{ ._table = t };
                    },
                    .vector => blk: {
                        const E = FT.Elem;
                        if (E == Str) break :blk self._table.getStringVector(slot);
                        if (comptime isFbsTable(E)) break :blk self._table.getTableVector(E, slot);
                        if (comptime isFbsStruct(E)) break :blk self._table.getStructVector(E, slot);
                        break :blk self._table.getScalarVector(E, slot);
                    },
                    .@"union" => blk: {
                        const U = FT.Def;
                        const tag = self._table.getScalar(U.Tag, slot, .NONE);
                        if (tag == .NONE) break :blk null;
                        const target = self._table.getOffsetTarget(slot + 1) orelse break :blk null;
                        const uinfo = @typeInfo(U).@"union";
                        inline for (uinfo.field_names, uinfo.field_types) |name, VariantT| {
                            if (tag == @field(U.Tag, name)) {
                                if (VariantT == []const u8) {
                                    break :blk @unionInit(U, name, readStringAt(self._table.buf, target));
                                } else if (comptime isTableView(VariantT)) {
                                    break :blk @unionInit(U, name, .{ ._table = .{ .buf = self._table.buf, .pos = target } });
                                } else if (comptime isStructView(VariantT)) {
                                    break :blk @unionInit(U, name, .{ ._buf = self._table.buf, ._pos = target });
                                } else {
                                    @compileError("unsupported union variant: " ++ @typeName(VariantT));
                                }
                            }
                        }
                        break :blk null;
                    },
                    .union_vector => self._table.getUnionVector(FT.Def, slot),
                    .deprecated, .deprecated_union => @compileError("cannot read deprecated field"),
                    .struct_ref => @compileError("StructRef is only valid for union inputs"),
                };
            }

            return switch (@typeInfo(FT)) {
                .optional => |opt| if (comptime isFbsStruct(opt.child))
                    self._table.getStruct(opt.child, slot)
                else
                    self._table.getOptionalScalar(opt.child, slot),
                else => blk: {
                    const defaults: T = .{};
                    break :blk self._table.getScalar(FT, slot, @field(defaults, @tagName(field)));
                },
            };
        }

        pub inline fn getUnionType(self: @This(), comptime field: std.meta.FieldEnum(T)) UnionTypeView(T, field) {
            const idx = comptime fieldIndex(T, @tagName(field));
            const slot = comptime tableLayout(T).slots[idx];
            const FT = @typeInfo(T).@"struct".field_types[idx];
            return switch (comptime fieldKindOf(FT).?) {
                .@"union" => self._table.getScalar(FT.Def.Tag, slot, .NONE),
                .union_vector => self._table.getScalarVector(FT.Def.Tag, slot),
                else => unreachable,
            };
        }

        pub inline fn getNested(self: @This(), comptime field: std.meta.FieldEnum(T)) ?View(NestedTableType(T, field)) {
            const bytes = self.get(field) orelse return null;
            return open(NestedTableType(T, field), bytes);
        }

        pub fn getNestedVerified(self: @This(), comptime field: std.meta.FieldEnum(T)) VerifyError!?View(NestedTableType(T, field)) {
            const bytes = self.get(field) orelse return null;
            return try openVerified(NestedTableType(T, field), bytes);
        }
    };
}

pub fn MutView(comptime T: type) type {
    return struct {
        _buf: []u8,
        _pos: usize,

        pub const Schema = T;

        pub inline fn asView(self: @This()) View(T) {
            return .{ ._table = .{ .buf = self._buf, .pos = self._pos } };
        }

        pub inline fn get(self: @This(), comptime field: std.meta.FieldEnum(T)) TableFieldView(T, field) {
            return self.asView().get(field);
        }

        /// Mutates an existing scalar, optional scalar, enum, or inline struct field in place.
        /// Returns `false` if the field is absent from the vtable (default-omitted).
        pub inline fn set(self: @This(), comptime field: std.meta.FieldEnum(T), val: MutFieldInput(T, field)) bool {
            const idx = comptime fieldIndex(T, @tagName(field));
            const slot = comptime tableLayout(T).slots[idx];
            const tbl: Table = .{ .buf = self._buf, .pos = self._pos };
            const off = tbl.fieldOffset(slot);
            if (off == 0) return false;
            const ValT = MutFieldInput(T, field);
            if (comptime isFbsStruct(ValT)) {
                const sl = comptime structLayout(ValT);
                writeStruct(ValT, val, self._buf[self._pos + off ..][0..sl.byte_size]);
            } else {
                writeScalar(ValT, self._buf[self._pos + off ..], val);
            }
            return true;
        }

        pub inline fn getMutStruct(self: @This(), comptime field: std.meta.FieldEnum(T)) ?MutStructView(MutFieldInput(T, field)) {
            const idx = comptime fieldIndex(T, @tagName(field));
            const slot = comptime tableLayout(T).slots[idx];
            const S = comptime MutFieldInput(T, field);
            comptime {
                if (!isFbsStruct(S)) @compileError("field '" ++ @tagName(field) ++ "' is not an inline struct");
            }
            const tbl: Table = .{ .buf = self._buf, .pos = self._pos };
            const off = tbl.fieldOffset(slot);
            if (off == 0) return null;
            return .{ ._buf = self._buf, ._pos = self._pos + off };
        }

        pub inline fn getMutTable(self: @This(), comptime field: std.meta.FieldEnum(T)) ?MutView(@typeInfo(T).@"struct".field_types[fieldIndex(T, @tagName(field))].Target) {
            const idx = comptime fieldIndex(T, @tagName(field));
            const slot = comptime tableLayout(T).slots[idx];
            const FT = @typeInfo(T).@"struct".field_types[idx];
            comptime {
                if (fieldKindOf(FT) != .table_ref) @compileError("field '" ++ @tagName(field) ++ "' is not a table reference");
            }
            const tbl: Table = .{ .buf = self._buf, .pos = self._pos };
            const target = tbl.getOffsetTarget(slot) orelse return null;
            return .{ ._buf = self._buf, ._pos = target };
        }

        pub inline fn getMutBytes(self: @This(), comptime field: std.meta.FieldEnum(T)) ?[]u8 {
            const idx = comptime fieldIndex(T, @tagName(field));
            const slot = comptime tableLayout(T).slots[idx];
            const FT = @typeInfo(T).@"struct".field_types[idx];
            comptime {
                if (fieldKindOf(FT) != .bytes) @compileError("field '" ++ @tagName(field) ++ "' is not a Bytes field");
            }
            const tbl: Table = .{ .buf = self._buf, .pos = self._pos };
            const vec_pos = tbl.getOffsetTarget(slot) orelse return null;
            const len = readScalar(UOffset, self._buf, vec_pos);
            return self._buf[vec_pos + 4 .. vec_pos + 4 + len];
        }
    };
}

// --- Entry Points ---

pub inline fn open(comptime T: type, buf: []const u8) View(T) {
    return .{ ._table = Table.root(buf) };
}

pub inline fn openSizePrefixed(comptime T: type, buf: []const u8) View(T) {
    return .{ ._table = Table.rootSizePrefixed(buf) };
}

pub fn openVerified(comptime T: type, buf: []const u8) VerifyError!View(T) {
    return openVerifiedWithOpts(T, buf, .{});
}

pub fn openVerifiedWithOpts(comptime T: type, buf: []const u8, opts: VerifierOpts) VerifyError!View(T) {
    var v = Verifier.initWithOpts(buf, opts);
    const root_pos = try v.verifyRoot(tableFileIdentifier(T));
    try verifyTable(T, &v, root_pos);
    return .{ ._table = .{ .buf = buf, .pos = root_pos } };
}

pub fn openVerifiedNoId(comptime T: type, buf: []const u8) VerifyError!View(T) {
    var v = Verifier.init(buf);
    const root_pos = try v.verifyRoot(null);
    try verifyTable(T, &v, root_pos);
    return .{ ._table = .{ .buf = buf, .pos = root_pos } };
}

pub fn openVerifiedSizePrefixed(comptime T: type, buf: []const u8) VerifyError!View(T) {
    return openVerifiedSizePrefixedWithOpts(T, buf, .{});
}

pub fn openVerifiedSizePrefixedWithOpts(comptime T: type, buf: []const u8, opts: VerifierOpts) VerifyError!View(T) {
    if (buf.len < 4) return error.OutOfBounds;
    const size = readScalar(UOffset, buf, 0);
    const end = std.math.add(usize, 4, size) catch return error.OutOfBounds;
    if (end > buf.len) return error.OutOfBounds;
    return openVerifiedWithOpts(T, buf[4..end], opts);
}

pub inline fn openMut(comptime T: type, buf: []u8) MutView(T) {
    return .{ ._buf = buf, ._pos = readScalar(UOffset, buf, 0) };
}

pub fn openMutVerified(comptime T: type, buf: []u8) VerifyError!MutView(T) {
    const view = try openVerified(T, buf);
    return .{ ._buf = buf, ._pos = view._table.pos };
}

// --- Key Lookup ---

pub fn KeyType(comptime T: type) type {
    comptime {
        if (!@hasDecl(T, "_fbs") or !@hasField(@TypeOf(T._fbs), "key")) {
            @compileError(@typeName(T) ++ " has no (key) field");
        }
        const idx = fieldIndex(T, @tagName(T._fbs.key));
        const FT = @typeInfo(T).@"struct".field_types[idx];
        return if (FT == Str) []const u8 else FT;
    }
}

pub fn lookupByKey(comptime T: type, vec: TableVector(T), key: KeyType(T)) ?View(T) {
    const key_field: std.meta.FieldEnum(T) = comptime T._fbs.key;
    const KT = comptime KeyType(T);
    var lo: usize = 0;
    var hi: usize = vec.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const item = vec.at(mid);
        const ord = if (KT == []const u8)
            std.mem.order(u8, item.get(key_field) orelse "", key)
        else
            orderScalar(KT, item.get(key_field), key);
        switch (ord) {
            .lt => lo = mid + 1,
            .gt => hi = mid,
            .eq => return item,
        }
    }
    return null;
}

// --- Zero-Codegen Generic JSON Serializer ---

fn enumTagName(comptime E: type, val: E) ?[]const u8 {
    const einfo = @typeInfo(E).@"enum";
    const EInfoT = @TypeOf(einfo);
    if (comptime @hasField(EInfoT, "names")) {
        inline for (einfo.names, einfo.values) |name, v| {
            if (@backingInt(val) == v) return name;
        }
        return null;
    } else if (comptime @hasField(EInfoT, "field_names")) {
        inline for (einfo.field_names, einfo.field_values) |name, v| {
            if (@backingInt(val) == v) return name;
        }
        return null;
    } else {
        inline for (einfo.fields) |f| {
            if (@backingInt(val) == f.value) return f.name;
        }
        return null;
    }
}

fn writeJsonIndentW(w: anytype, opts: JsonOpts, depth: u32) anyerror!void {
    if (!opts.pretty) return;
    try w.writeAll("\n");
    const total: usize = @as(usize, depth) * @as(usize, opts.indent_width);
    for (0..total) |_| try w.writeAll(" ");
}

fn writeJsonStrW(w: anytype, s: []const u8) anyerror!void {
    try w.writeAll("\"");
    for (s) |c| switch (c) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        0x08 => try w.writeAll("\\b"),
        0x0c => try w.writeAll("\\f"),
        else => if (c < 0x20) try w.print("\\u00{x:0>2}", .{c}) else try w.writeAll(&.{c}),
    };
    try w.writeAll("\"");
}

fn dumpScalarJsonW(comptime T: type, val: T, w: anytype) anyerror!void {
    switch (@typeInfo(T)) {
        .bool => try w.writeAll(if (val) "true" else "false"),
        .int => try w.print("{d}", .{val}),
        .float => if (std.math.isNan(val) or std.math.isInf(val)) try w.writeAll("null") else try w.print("{d}", .{val}),
        .@"enum" => {
            if (comptime @hasDecl(T, "is_bit_flags") and T.is_bit_flags) {
                const raw = @backingInt(val);
                if (raw == 0) {
                    try w.writeAll("0");
                    return;
                }
                const einfo = @typeInfo(T).@"enum";
                const EInfoT = @TypeOf(einfo);
                var remaining = raw;
                var count: usize = 0;
                try w.writeAll("\"");
                if (comptime @hasField(EInfoT, "names")) {
                    inline for (einfo.names, einfo.values) |name, v| {
                        const mask: @TypeOf(raw) = @intCast(v);
                        if (mask != 0 and (raw & mask) == mask) {
                            if (count > 0) try w.writeAll(" | ");
                            try w.writeAll(name);
                            remaining &= ~mask;
                            count += 1;
                        }
                    }
                } else if (comptime @hasField(EInfoT, "field_names")) {
                    inline for (einfo.field_names, einfo.field_values) |name, v| {
                        const mask: @TypeOf(raw) = @intCast(v);
                        if (mask != 0 and (raw & mask) == mask) {
                            if (count > 0) try w.writeAll(" | ");
                            try w.writeAll(name);
                            remaining &= ~mask;
                            count += 1;
                        }
                    }
                } else {
                    inline for (einfo.fields) |f| {
                        const mask: @TypeOf(raw) = @intCast(f.value);
                        if (mask != 0 and (raw & mask) == mask) {
                            if (count > 0) try w.writeAll(" | ");
                            try w.writeAll(f.name);
                            remaining &= ~mask;
                            count += 1;
                        }
                    }
                }
                if (remaining != 0) {
                    if (count > 0) try w.writeAll(" | ");
                    try w.print("0x{x}", .{remaining});
                }
                try w.writeAll("\"");
            } else if (enumTagName(T, val)) |tname| {
                try writeJsonStrW(w, tname);
            } else {
                try w.print("{d}", .{@backingInt(val)});
            }
        },
        else => unreachable,
    }
}

fn dumpStructJsonW(comptime S: type, sv: StructView(S), w: anytype, opts: JsonOpts, depth: u32) anyerror!void {
    if (depth >= opts.max_depth) {
        ignore(sv);
        try w.writeAll("null");
        return;
    }
    const sinfo = @typeInfo(S).@"struct";
    if (comptime sinfo.field_names.len == 0) {
        ignore(sv);
        try w.writeAll("{}");
        return;
    }
    try w.writeAll("{");
    inline for (sinfo.field_names, sinfo.field_types, 0..) |fname, FT, i| {
        if (i > 0) try w.writeAll(",");
        try writeJsonIndentW(w, opts, depth + 1);
        try writeJsonStrW(w, fname);
        try w.writeAll(if (opts.pretty) ": " else ":");
        const fv = sv.get(@field(std.meta.FieldEnum(S), fname));
        switch (@typeInfo(FT)) {
            .array => |a| {
                try w.writeAll("[");
                for (0..a.len) |j| {
                    if (j > 0) try w.writeAll(if (opts.pretty) ", " else ",");
                    if (comptime isFbsStruct(a.child)) try dumpStructJsonW(a.child, fv.at(j), w, opts, depth + 1) else try dumpScalarJsonW(a.child, fv.at(j), w);
                }
                try w.writeAll("]");
            },
            else => if (comptime isFbsStruct(FT)) try dumpStructJsonW(FT, fv, w, opts, depth + 1) else try dumpScalarJsonW(FT, fv, w),
        }
    }
    try writeJsonIndentW(w, opts, depth);
    try w.writeAll("}");
}

fn dumpUnionValJsonW(comptime U: type, uv: U, w: anytype, opts: JsonOpts, depth: u32) anyerror!void {
    switch (uv) {
        inline else => |payload| {
            const PT = @TypeOf(payload);
            if (PT == []const u8) try writeJsonStrW(w, payload) else if (comptime isTableView(PT)) try dumpTableJsonW(PT.Schema, payload, w, opts, depth) else if (comptime isStructView(PT)) try dumpStructJsonW(PT.Schema, payload, w, opts, depth);
        },
    }
}

fn dumpTableJsonW(comptime T: type, view: View(T), w: anytype, opts: JsonOpts, depth: u32) anyerror!void {
    if (depth >= opts.max_depth) {
        try w.writeAll("null");
        return;
    }
    if (comptime !hasActiveFields(T)) {
        ignore(view);
        try w.writeAll("{}");
        return;
    }
    try w.writeAll("{");
    const sinfo = @typeInfo(T).@"struct";
    var wrote: usize = 0;
    inline for (sinfo.field_names, sinfo.field_types) |fname, FT| {
        const fk = comptime fieldKindOf(FT);
        const f_enum = comptime @field(std.meta.FieldEnum(T), fname);
        if (comptime fk) |k| {
            switch (k) {
                .deprecated, .deprecated_union, .struct_ref => {},
                .string => if (view.get(f_enum)) |s| {
                    if (wrote > 0) try w.writeAll(",");
                    wrote += 1;
                    try writeJsonIndentW(w, opts, depth + 1);
                    try writeJsonStrW(w, fname);
                    try w.writeAll(if (opts.pretty) ": " else ":");
                    try writeJsonStrW(w, s);
                },
                .bytes => if (view.get(f_enum)) |bs| {
                    if (wrote > 0) try w.writeAll(",");
                    wrote += 1;
                    try writeJsonIndentW(w, opts, depth + 1);
                    try writeJsonStrW(w, fname);
                    try w.writeAll(if (opts.pretty) ": " else ":");
                    switch (opts.bytes_format) {
                        .hex => {
                            try w.writeAll("\"0x");
                            for (bs) |byte| try w.print("{x:0>2}", .{byte});
                            try w.writeAll("\"");
                        },
                        .array => {
                            try w.writeAll("[");
                            for (bs, 0..) |byte, j| {
                                if (j > 0) try w.writeAll(if (opts.pretty) ", " else ",");
                                try w.print("{d}", .{byte});
                            }
                            try w.writeAll("]");
                        },
                    }
                },
                .table_ref => if (view.get(f_enum)) |sub| {
                    if (wrote > 0) try w.writeAll(",");
                    wrote += 1;
                    try writeJsonIndentW(w, opts, depth + 1);
                    try writeJsonStrW(w, fname);
                    try w.writeAll(if (opts.pretty) ": " else ":");
                    try dumpTableJsonW(FT.Target, sub, w, opts, depth + 1);
                },
                .vector => if (view.get(f_enum)) |vec| {
                    if (wrote > 0) try w.writeAll(",");
                    wrote += 1;
                    try writeJsonIndentW(w, opts, depth + 1);
                    try writeJsonStrW(w, fname);
                    try w.writeAll(if (opts.pretty) ": " else ":");
                    const E = FT.Elem;
                    try w.writeAll("[");
                    for (0..vec.len) |j| {
                        if (j > 0) try w.writeAll(if (opts.pretty) ", " else ",");
                        if (E == Str) try writeJsonStrW(w, vec.at(j)) else if (comptime isFbsTable(E)) try dumpTableJsonW(E, vec.at(j), w, opts, depth + 1) else if (comptime isFbsStruct(E)) try dumpStructJsonW(E, vec.at(j), w, opts, depth + 1) else try dumpScalarJsonW(E, vec.at(j), w);
                    }
                    try w.writeAll("]");
                },
                .@"union" => if (view.get(f_enum)) |uv| {
                    if (wrote > 0) try w.writeAll(",");
                    wrote += 1;
                    try writeJsonIndentW(w, opts, depth + 1);
                    try writeJsonStrW(w, fname ++ "_type");
                    try w.writeAll(if (opts.pretty) ": " else ":");
                    try writeJsonStrW(w, @tagName(uv));
                    try w.writeAll(",");
                    try writeJsonIndentW(w, opts, depth + 1);
                    try writeJsonStrW(w, fname);
                    try w.writeAll(if (opts.pretty) ": " else ":");
                    try dumpUnionValJsonW(FT.Def, uv, w, opts, depth + 1);
                },
                .union_vector => if (view.get(f_enum)) |uvec| {
                    if (wrote > 0) try w.writeAll(",");
                    wrote += 1;
                    try writeJsonIndentW(w, opts, depth + 1);
                    try writeJsonStrW(w, fname ++ "_type");
                    try w.writeAll(if (opts.pretty) ": " else ":");
                    try w.writeAll("[");
                    for (0..uvec.len) |j| {
                        if (j > 0) try w.writeAll(if (opts.pretty) ", " else ",");
                        try dumpScalarJsonW(FT.Def.Tag, uvec.typeAt(j), w);
                    }
                    try w.writeAll("],");
                    try writeJsonIndentW(w, opts, depth + 1);
                    try writeJsonStrW(w, fname);
                    try w.writeAll(if (opts.pretty) ": " else ":");
                    try w.writeAll("[");
                    for (0..uvec.len) |j| {
                        if (j > 0) try w.writeAll(if (opts.pretty) ", " else ",");
                        if (uvec.at(j)) |elem| try dumpUnionValJsonW(FT.Def, elem, w, opts, depth + 1) else try w.writeAll("null");
                    }
                    try w.writeAll("]");
                },
            }
        } else {
            switch (@typeInfo(FT)) {
                .optional => |opt| {
                    if (comptime isFbsStruct(opt.child)) {
                        if (view.get(f_enum)) |sv| {
                            if (wrote > 0) try w.writeAll(",");
                            wrote += 1;
                            try writeJsonIndentW(w, opts, depth + 1);
                            try writeJsonStrW(w, fname);
                            try w.writeAll(if (opts.pretty) ": " else ":");
                            try dumpStructJsonW(opt.child, sv, w, opts, depth + 1);
                        }
                    } else if (view.get(f_enum)) |sv| {
                        if (wrote > 0) try w.writeAll(",");
                        wrote += 1;
                        try writeJsonIndentW(w, opts, depth + 1);
                        try writeJsonStrW(w, fname);
                        try w.writeAll(if (opts.pretty) ": " else ":");
                        try dumpScalarJsonW(opt.child, sv, w);
                    } else if (opts.emit_defaults) {
                        if (wrote > 0) try w.writeAll(",");
                        wrote += 1;
                        try writeJsonIndentW(w, opts, depth + 1);
                        try writeJsonStrW(w, fname);
                        try w.writeAll(if (opts.pretty) ": null" else ":null");
                    }
                },
                else => if (opts.emit_defaults or view.hasField(f_enum)) {
                    if (wrote > 0) try w.writeAll(",");
                    wrote += 1;
                    try writeJsonIndentW(w, opts, depth + 1);
                    try writeJsonStrW(w, fname);
                    try w.writeAll(if (opts.pretty) ": " else ":");
                    try dumpScalarJsonW(FT, view.get(f_enum), w);
                },
            }
        }
    }
    if (wrote > 0) try writeJsonIndentW(w, opts, depth);
    try w.writeAll("}");
}

/// Zero-allocation generic JSON dumper writing directly to any writer supporting `writeAll` and `print`.
pub fn dumpJson(comptime T: type, view: View(T), w: anytype, opts: JsonOpts) anyerror!void {
    try dumpTableJsonW(T, view, w, opts, 0);
}

const ArrayListJsonSink = struct {
    gpa: std.mem.Allocator,
    out: *std.ArrayList(u8),

    pub fn writeAll(self: *@This(), s: []const u8) !void {
        try self.out.appendSlice(self.gpa, s);
    }

    pub fn print(self: *@This(), comptime fmt: []const u8, args: anytype) !void {
        var stack_buf: [128]u8 = undefined;
        if (std.fmt.bufPrint(&stack_buf, fmt, args)) |slice| {
            try self.out.appendSlice(self.gpa, slice);
        } else |_| {
            const tmp = try self.gpa.print(fmt, args);
            defer self.gpa.free(tmp);
            try self.out.appendSlice(self.gpa, tmp);
        }
    }
};

pub fn appendJson(comptime T: type, gpa: std.mem.Allocator, out: *std.ArrayList(u8), view: View(T), opts: JsonOpts) !void {
    var sink: ArrayListJsonSink = .{ .gpa = gpa, .out = out };
    try dumpJson(T, view, &sink, opts);
}

pub fn toJsonAlloc(comptime T: type, gpa: std.mem.Allocator, view: View(T), opts: JsonOpts) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try appendJson(T, gpa, &out, view, opts);
    return out.toOwnedSlice(gpa);
}

// --- Raw Table Reader ---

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

    pub inline fn getStruct(self: Table, comptime S: type, comptime id: u16) ?StructView(S) {
        const off = self.fieldOffset(id);
        if (off == 0) return null;
        return .{ ._buf = self.buf, ._pos = self.pos + off };
    }

    pub inline fn getUnionVector(self: Table, comptime U: type, comptime type_id: u16) ?UnionVector(U) {
        const types = self.getScalarVector(U.Tag, type_id) orelse return null;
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

    pub inline fn getStructVector(self: Table, comptime S: type, comptime id: u16) ?StructVector(S) {
        const vec_pos = self.getOffsetTarget(id) orelse return null;
        const len = readScalar(UOffset, self.buf, vec_pos);
        return .{ .buf = self.buf, .data_pos = vec_pos + 4, .len = len };
    }
};

// --- Bounds, Alignment & Depth Verifier ---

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

    pub fn initWithOpts(buf: []const u8, opts: VerifierOpts) Verifier {
        return .{
            .buf = buf,
            .max_depth = opts.max_depth,
            .max_tables = opts.max_tables,
            .check_alignment = opts.check_alignment,
        };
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

    pub fn verifyTableField(self: *Verifier, vt: VerifiedTable, comptime id: u16, comptime T: type, required: bool) VerifyError!void {
        const pos = try self.fieldPos(vt, id, 4, 4) orelse {
            if (required) return error.MissingRequiredField;
            return;
        };
        const rel = readScalar(UOffset, self.buf, pos);
        const child_pos = std.math.add(usize, pos, rel) catch return error.OutOfBounds;
        self.depth += 1;
        defer self.depth -= 1;
        try verifyTable(T, self, child_pos);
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
            try verifyTable(T, self, child_pos);
        }
    }

    pub fn verifyUnionField(self: *Verifier, vt: VerifiedTable, comptime id: u16, comptime U: type, required: bool) VerifyError!void {
        try self.verifyScalar(vt, id, u8, required);
        const tag_pos = try self.fieldPos(vt, id, 1, 1) orelse return;
        const tag: U.Tag = @fromBackingInt(self.buf[tag_pos]);
        if (tag == .NONE) {
            if (required) return error.MissingRequiredField;
            return;
        }
        const uinfo = @typeInfo(U).@"union";
        inline for (uinfo.field_names, uinfo.field_types) |name, VariantT| {
            if (tag == @field(U.Tag, name)) {
                if (VariantT == []const u8) {
                    try self.verifyString(vt, id + 1, true);
                } else if (comptime isTableView(VariantT)) {
                    try self.verifyTableField(vt, id + 1, VariantT.Schema, true);
                } else if (comptime isStructView(VariantT)) {
                    try self.verifyUnionStruct(vt, id + 1, VariantT.byte_size, VariantT.alignment, true);
                } else {
                    @compileError("unsupported union variant: " ++ @typeName(VariantT));
                }
                return;
            }
        }
    }

    pub fn verifyUnionVector(self: *Verifier, vt: VerifiedTable, comptime id: u16, comptime U: type, required: bool) VerifyError!void {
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
        const uinfo = @typeInfo(U).@"union";
        for (0..types_len) |i| {
            const tag: U.Tag = @fromBackingInt(self.buf[types_vec_pos + 4 + i]);
            if (tag == .NONE) continue;
            const elem_pos = vals_vec_pos + 4 + i * 4;
            blk: {
                inline for (uinfo.field_names, uinfo.field_types) |name, VariantT| {
                    if (tag == @field(U.Tag, name)) {
                        if (VariantT == []const u8) {
                            try self.verifyStringAt(elem_pos);
                        } else if (comptime isTableView(VariantT)) {
                            const elem_rel = readScalar(UOffset, self.buf, elem_pos);
                            const child_pos = std.math.add(usize, elem_pos, elem_rel) catch return error.OutOfBounds;
                            try verifyTable(VariantT.Schema, self, child_pos);
                        } else if (comptime isStructView(VariantT)) {
                            const elem_rel = readScalar(UOffset, self.buf, elem_pos);
                            const child_pos = std.math.add(usize, elem_pos, elem_rel) catch return error.OutOfBounds;
                            try self.verifyRange(child_pos, VariantT.byte_size, VariantT.alignment);
                        } else {
                            @compileError("unsupported union variant: " ++ @typeName(VariantT));
                        }
                        break :blk;
                    }
                }
            }
        }
    }
};

pub fn hasActiveFields(comptime T: type) bool {
    return comptime blk: {
        for (@typeInfo(T).@"struct".field_types) |FT| {
            const fk = fieldKindOf(FT);
            if (fk != .deprecated and fk != .deprecated_union) break :blk true;
        }
        break :blk false;
    };
}

pub fn verifyTable(comptime T: type, v: *Verifier, pos: usize) VerifyError!void {
    const vt = try v.verifyTableHeader(pos);
    if (comptime !hasActiveFields(T)) {
        ignore(vt);
        return;
    }
    const sinfo = @typeInfo(T).@"struct";
    const layout = comptime tableLayout(T);

    inline for (sinfo.field_names, sinfo.field_types, 0..) |fname, FT, i| {
        const slot = layout.slots[i];
        const req = comptime isFieldRequired(T, fname);
        const fa = comptime fieldForceAlign(T, fname);

        if (comptime fieldKindOf(FT)) |fk| {
            switch (fk) {
                .string => try v.verifyString(vt, slot, req),
                .bytes => try v.verifyScalarVector(vt, slot, 1, @max(1, fa), req),
                .table_ref => try v.verifyTableField(vt, slot, FT.Target, req),
                .vector => {
                    const E = FT.Elem;
                    if (E == Str) {
                        try v.verifyStringVector(vt, slot, req);
                    } else if (comptime isFbsTable(E)) {
                        try v.verifyTableVector(vt, slot, E, req);
                    } else if (comptime isFbsStruct(E)) {
                        const sl = comptime structLayout(E);
                        try v.verifyScalarVector(vt, slot, sl.byte_size, @max(sl.alignment, fa), req);
                    } else {
                        try v.verifyScalarVector(vt, slot, @sizeOf(E), @max(@alignOf(E), fa), req);
                    }
                },
                .@"union" => try v.verifyUnionField(vt, slot, FT.Def, req),
                .union_vector => try v.verifyUnionVector(vt, slot, FT.Def, req),
                .deprecated, .deprecated_union => {},
                .struct_ref => @compileError("StructRef is only valid for union inputs"),
            }
        } else {
            switch (@typeInfo(FT)) {
                .optional => |opt| {
                    if (comptime isFbsStruct(opt.child)) {
                        const sl = comptime structLayout(opt.child);
                        try v.verifyStruct(vt, slot, sl.byte_size, @max(sl.alignment, fa), req);
                    } else {
                        try v.verifyScalar(vt, slot, opt.child, req);
                    }
                },
                else => try v.verifyScalar(vt, slot, FT, req),
            }
        }
    }
}

// --- Back-to-Front Builder with O(1) Hash-Indexed VTable Deduplication ---

pub fn VecInputSlice(comptime ElemT: type) type {
    if (ElemT == Str) return []const Str;
    if (isFbsTable(ElemT)) return []const Ref(ElemT);
    return []const ElemT;
}

const VTableEntry = struct {
    head: u32,
    hash: u32,
};

inline fn hashU16(h: u32, v: u16) u32 {
    var x = (h ^ (v & 0xff)) *% 0x01000193;
    x = (x ^ (v >> 8)) *% 0x01000193;
    return x;
}

fn compareTableRefKeys(comptime T: type, buf: []const u8, a: Ref(T), b: Ref(T)) std.math.Order {
    std.debug.assert(a != .none and b != .none);
    const key_field: std.meta.FieldEnum(T) = comptime T._fbs.key;
    const KT = comptime KeyType(T);
    const va: View(T) = .{ ._table = .{ .buf = buf, .pos = buf.len - @backingInt(a) } };
    const vb: View(T) = .{ ._table = .{ .buf = buf, .pos = buf.len - @backingInt(b) } };
    return if (KT == []const u8)
        std.mem.order(u8, va.get(key_field) orelse "", vb.get(key_field) orelse "")
    else
        orderScalar(KT, va.get(key_field), vb.get(key_field));
}

fn siftDownRefs(comptime T: type, buf: []const u8, items: []Ref(T), start: usize, end: usize) void {
    var root = start;
    while (root * 2 + 1 < end) {
        var child = root * 2 + 1;
        if (child + 1 < end and compareTableRefKeys(T, buf, items[child], items[child + 1]) == .lt) {
            child += 1;
        }
        if (compareTableRefKeys(T, buf, items[root], items[child]) == .lt) {
            const tmp = items[root];
            items[root] = items[child];
            items[child] = tmp;
            root = child;
        } else {
            return;
        }
    }
}

fn sortRefsByKey(comptime T: type, buf: []const u8, items: []Ref(T)) void {
    if (items.len <= 1) return;
    var i: usize = items.len / 2;
    while (i > 0) {
        i -= 1;
        siftDownRefs(T, buf, items, i, items.len);
    }
    var end: usize = items.len;
    while (end > 1) {
        end -= 1;
        const tmp = items[0];
        items[0] = items[end];
        items[end] = tmp;
        siftDownRefs(T, buf, items, 0, end);
    }
}

pub const Builder = struct {
    gpa: std.mem.Allocator,
    buf: []u8 = &.{},
    head: usize = 0,
    min_align: usize = 1,
    vtable_slots: std.ArrayList(u32) = .empty,
    vtables: std.ArrayList(VTableEntry) = .empty,
    vt_buckets: std.ArrayList(u32) = .empty,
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
        self.vt_buckets.deinit(self.gpa);
        self.* = undefined;
    }

    pub fn reset(self: *Builder) void {
        self.head = 0;
        self.min_align = 1;
        self.vtable_slots.clearRetainingCapacity();
        self.vtables.clearRetainingCapacity();
        @memset(self.vt_buckets.items, 0);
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

    fn rehashVTables(self: *Builder, new_cap: usize) !void {
        try self.vt_buckets.resize(self.gpa, new_cap);
        @memset(self.vt_buckets.items, 0);
        const mask = new_cap - 1;
        for (self.vtables.items, 0..) |entry, idx| {
            var slot: usize = entry.hash & mask;
            while (self.vt_buckets.items[slot] != 0) {
                slot = (slot + 1) & mask;
            }
            self.vt_buckets.items[slot] = @intCast(idx + 1);
        }
    }

    // --- Typed High-Level Builders ---

    pub fn createStr(self: *Builder, s: []const u8) !Str {
        return @fromBackingInt(try self.createString(s));
    }

    pub fn createBytes(self: *Builder, bytes: []const u8) !Bytes {
        return self.createBytesAligned(bytes, 1);
    }

    pub fn createBytesAligned(self: *Builder, bytes: []const u8, force_align: usize) !Bytes {
        try self.startVector(1, bytes.len, @max(1, force_align));
        try self.pushBytesUnaligned(bytes);
        return @fromBackingInt(try self.endVector(bytes.len));
    }

    pub fn createBytesFor(self: *Builder, comptime T: type, comptime field: std.meta.FieldEnum(T), bytes: []const u8) !Bytes {
        return self.createBytesAligned(bytes, comptime fieldForceAlign(T, @tagName(field)));
    }

    pub fn createVecFor(self: *Builder, comptime T: type, comptime field: std.meta.FieldEnum(T), items: VecInputSlice(
        @typeInfo(T).@"struct".field_types[fieldIndex(T, @tagName(field))].Elem,
    )) !@typeInfo(T).@"struct".field_types[fieldIndex(T, @tagName(field))] {
        const FT = @typeInfo(T).@"struct".field_types[comptime fieldIndex(T, @tagName(field))];
        return self.createVecAligned(FT.Elem, items, comptime fieldForceAlign(T, @tagName(field)));
    }

    /// Writes a struct out-of-line in the buffer (for struct variants inside unions).
    pub fn createStruct(self: *Builder, comptime S: type, val: S) !StructRef(S) {
        std.debug.assert(!self.nested);
        const layout = comptime structLayout(S);
        try self.prep(layout.alignment, layout.byte_size);
        var raw: [layout.byte_size]u8 = undefined;
        writeStruct(S, val, &raw);
        try self.pushBytesUnaligned(&raw);
        return @fromBackingInt(@as(Offset, @intCast(self.head)));
    }

    pub fn createVec(self: *Builder, comptime ElemT: type, items: VecInputSlice(ElemT)) !Vec(ElemT) {
        return self.createVecAligned(ElemT, items, 1);
    }

    pub fn createVecAligned(self: *Builder, comptime ElemT: type, items: VecInputSlice(ElemT), force_align: usize) !Vec(ElemT) {
        if (ElemT == Str or comptime isFbsTable(ElemT)) {
            try self.startVector(4, items.len, @max(4, force_align));
            var i = items.len;
            while (i > 0) {
                i -= 1;
                try self.pushUOffset(@backingInt(items[i]));
            }
            return @fromBackingInt(try self.endVector(items.len));
        } else if (comptime isFbsStruct(ElemT)) {
            const layout = comptime structLayout(ElemT);
            try self.startVector(layout.byte_size, items.len, @max(layout.alignment, force_align));
            var i = items.len;
            while (i > 0) {
                i -= 1;
                var raw: [layout.byte_size]u8 = undefined;
                writeStruct(ElemT, items[i], &raw);
                try self.pushBytesUnaligned(&raw);
            }
            return @fromBackingInt(try self.endVector(items.len));
        } else {
            const off = try self.createScalarVectorAligned(ElemT, items, force_align);
            return @fromBackingInt(off);
        }
    }

    /// Sorts a copy of `refs` by `T`'s `(key)` field and builds a binary-searchable vector.
    pub fn createSortedVec(self: *Builder, comptime T: type, refs: []const Ref(T)) !Vec(T) {
        return self.createSortedVecAligned(T, refs, 1);
    }

    pub fn createSortedVecAligned(self: *Builder, comptime T: type, refs: []const Ref(T), force_align: usize) !Vec(T) {
        if (refs.len <= 1) return self.createVecAligned(T, refs, force_align);
        const tmp = try self.gpa.dupe(Ref(T), refs);
        defer self.gpa.free(tmp);
        return self.createSortedVecInPlaceAligned(T, tmp, force_align);
    }

    /// Zero-allocation variant that sorts `refs` in place before writing the vector.
    pub fn createSortedVecInPlace(self: *Builder, comptime T: type, refs: []Ref(T)) !Vec(T) {
        return self.createSortedVecInPlaceAligned(T, refs, 1);
    }

    pub fn createSortedVecInPlaceAligned(self: *Builder, comptime T: type, refs: []Ref(T), force_align: usize) !Vec(T) {
        sortRefsByKey(T, self.buf, refs);
        return self.createVecAligned(T, refs, force_align);
    }

    pub fn createUnionVec(self: *Builder, comptime U: type, items: []const Union(U)) !UnionVec(U) {
        try self.startVector(1, items.len, 1);
        var i = items.len;
        while (i > 0) {
            i -= 1;
            try self.pushScalarUnaligned(u8, items[i].tag);
        }
        const types_off = try self.endVector(items.len);

        try self.startVector(4, items.len, 4);
        i = items.len;
        while (i > 0) {
            i -= 1;
            if (items[i].tag == 0) {
                try self.pushScalarUnaligned(UOffset, 0);
            } else {
                try self.pushUOffset(items[i].off);
            }
        }
        const vals_off = try self.endVector(items.len);
        return .{ .types = types_off, .values = vals_off };
    }

    pub fn createTable(self: *Builder, comptime T: type, val: T) !Ref(T) {
        const sinfo = @typeInfo(T).@"struct";
        const layout = comptime tableLayout(T);
        const defaults: T = .{};

        try self.startTable(layout.total_slots);
        if (comptime !hasActiveFields(T)) {
            ignore(val);
            return @fromBackingInt(try self.endTable());
        }

        inline for (sinfo.field_names, sinfo.field_types, 0..) |fname, FT, i| {
            const slot = layout.slots[i];
            const fval = @field(val, fname);
            const fa = comptime fieldForceAlign(T, fname);

            if (comptime fieldKindOf(FT)) |fk| {
                switch (fk) {
                    .string, .bytes, .table_ref, .vector => try self.addOffset(slot, @backingInt(fval)),
                    .@"union" => {
                        try self.addScalar(u8, slot, fval.tag, 0);
                        try self.addOffset(slot + 1, fval.off);
                    },
                    .union_vector => {
                        try self.addOffset(slot, fval.types);
                        try self.addOffset(slot + 1, fval.values);
                    },
                    .deprecated, .deprecated_union => ignore(fval),
                    .struct_ref => @compileError("StructRef is only valid for union inputs"),
                }
            } else {
                switch (@typeInfo(FT)) {
                    .optional => |opt| {
                        if (comptime isFbsStruct(opt.child)) {
                            if (fval) |sv| {
                                const sl = comptime structLayout(opt.child);
                                var raw: [sl.byte_size]u8 = undefined;
                                writeStruct(opt.child, sv, &raw);
                                try self.addStructBytes(slot, &raw, @max(sl.alignment, fa));
                            }
                        } else {
                            try self.addOptionalScalar(opt.child, slot, fval);
                        }
                    },
                    else => try self.addScalar(FT, slot, fval, @field(defaults, fname)),
                }
            }
        }

        return @fromBackingInt(try self.endTable());
    }

    pub fn finishTable(self: *Builder, comptime T: type, root_ref: Ref(T)) !void {
        try self.finish(@backingInt(root_ref), tableFileIdentifier(T));
    }

    pub fn finishTableSizePrefixed(self: *Builder, comptime T: type, root_ref: Ref(T)) !void {
        try self.finishSizePrefixed(@backingInt(root_ref), tableFileIdentifier(T));
    }

    // --- Raw Low-Level Builders ---

    pub fn createString(self: *Builder, s: []const u8) !Offset {
        std.debug.assert(!self.nested);
        try self.prep(4, s.len + 1);
        try self.pushScalarUnaligned(u8, 0);
        try self.pushBytesUnaligned(s);
        try self.pushScalarUnaligned(UOffset, @intCast(s.len));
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

    pub fn createScalarVectorAligned(self: *Builder, comptime T: type, items: []const T, force_align: usize) !Offset {
        try self.startVector(@sizeOf(T), items.len, @max(@alignOf(T), force_align));
        if (comptime builtin.cpu.arch.endian() == .little and isByteExactScalar(T)) {
            if (items.len > 0) {
                try self.pushBytesUnaligned(std.mem.sliceAsBytes(items));
            }
        } else {
            var i = items.len;
            while (i > 0) {
                i -= 1;
                try self.pushScalarUnaligned(T, items[i]);
            }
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

        var h: u32 = 0x811c9dc5;
        h = hashU16(h, vt_size);
        h = hashU16(h, obj_size);
        for (0..num_fields) |i| {
            const entry: VOffset = if (self.vtable_slots.items[i] != 0)
                @intCast(table_head - self.vtable_slots.items[i])
            else
                0;
            h = hashU16(h, entry);
        }

        var existing_vt: ?u32 = null;
        if (self.vt_buckets.items.len > 0) {
            const mask = self.vt_buckets.items.len - 1;
            var slot: usize = h & mask;
            while (self.vt_buckets.items[slot] != 0) : (slot = (slot + 1) & mask) {
                const cand = self.vtables.items[self.vt_buckets.items[slot] - 1];
                if (cand.hash != h) continue;
                const cand_pos = self.buf.len - cand.head;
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
                    existing_vt = cand.head;
                    break;
                }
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
            const head_pos: u32 = @intCast(self.head);
            const new_idx: u32 = @intCast(self.vtables.items.len);
            try self.vtables.append(self.gpa, .{ .head = head_pos, .hash = h });

            if (self.vt_buckets.items.len == 0) {
                try self.rehashVTables(16);
            } else if ((self.vtables.items.len * 2) >= self.vt_buckets.items.len) {
                try self.rehashVTables(self.vt_buckets.items.len * 2);
            } else {
                const mask = self.vt_buckets.items.len - 1;
                var slot: usize = h & mask;
                while (self.vt_buckets.items[slot] != 0) {
                    slot = (slot + 1) & mask;
                }
                self.vt_buckets.items[slot] = new_idx + 1;
            }
            break :blk head_pos;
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

// --- End-to-End Declarative Schema Round-Trip Tests ---

test "v2 declarative schema: structs, fixed arrays, optional scalars, unions, sorted keys, nested fbs, mutation, size-prefix, and JSON" {
    const Perm = enum(u8) {
        Read = 1,
        Write = 2,
        Exec = 8,
        _,
        pub const is_bit_flags = true;
        pub inline fn has(self: @This(), flag: @This()) bool {
            return (@backingInt(self) & @backingInt(flag)) == @backingInt(flag);
        }
    };

    const Node = struct {
        coords: [3]f32 = splatArray(3, f32, 0),
        tag: u8 = 0,
        pub const _fbs = .{ .kind = .@"struct", .force_align = 16 };
    };

    const Weapon = struct {
        name: Str = .none,
        damage: i16 = 0,
        pub const _fbs = .{ .kind = .table, .key = .name };
    };

    const EmptyTable = struct {
        pub const _fbs = .{ .kind = .table };
    };

    const DeprecatedOnly = struct {
        legacy: Deprecated = .{},
        pub const _fbs = .{ .kind = .table };
    };

    const AnyItemTag = enum(u8) { NONE = 0, weapon = 1, node = 2, text = 3, _ };
    const AnyItem = union(enum) {
        weapon: View(Weapon),
        node: StructView(Node),
        text: []const u8,
        pub const Tag = AnyItemTag;
    };

    const Monster = struct {
        pos: ?Node = null,
        hp: i16 = 100,
        opt_shield: ?i16 = null,
        old_slot: Deprecated = .{},
        name: Str = .none,
        inventory: Bytes = .none,
        scores: Vec(u32) = .none,
        perms: Perm = @fromBackingInt(@as(u8, @backingInt(Perm.Read)) | @as(u8, @backingInt(Perm.Exec))),
        weapons: Vec(Weapon) = .none,
        parent: Ref(@This()) = .none,
        equipped: Union(AnyItem) = .none,
        bag: UnionVec(AnyItem) = .none,
        nested_weapon: Bytes = .none,
        name_hash: u32 = 0,
        empty_child: Ref(EmptyTable) = .none,
        dep_child: Ref(DeprecatedOnly) = .none,

        pub const _fbs = .{
            .kind = .table,
            .file_identifier = "MONS",
            .required = .{.name},
            .force_align = .{ .inventory = 16 },
            .nested = .{ .nested_weapon = Weapon },
            .hash = .{ .name_hash = HashAlgo.fnv1a_32 },
        };
    };

    try std.testing.expectEqual(@as(usize, 16), structLayout(Node).byte_size);
    try std.testing.expectEqual(@as(usize, 16), structLayout(Node).alignment);

    const gpa = std.testing.allocator;

    // Nested FlatBuffer containing a Weapon.
    var nested_b = try Builder.init(gpa, 64);
    defer nested_b.deinit();
    const nw_name = try nested_b.createStr("Dagger");
    const nw_root = try nested_b.createTable(Weapon, .{ .name = nw_name, .damage = 12 });
    try nested_b.finishTable(Weapon, nw_root);

    // Main Monster buffer (size-prefixed).
    var b = try Builder.init(gpa, 256);
    defer b.deinit();

    // Unsorted order on purpose: createSortedVec sorts them by `name`.
    const w_sword = try b.createTable(Weapon, .{ .name = try b.createStr("Sword"), .damage = 25 });
    const w_axe = try b.createTable(Weapon, .{ .name = try b.createStr("Axe"), .damage = 40 });
    const w_mace = try b.createTable(Weapon, .{ .name = try b.createStr("Mace"), .damage = 30 });
    try std.testing.expectEqual(@as(usize, 1), b.vtables.items.len);

    const weapons = try b.createSortedVec(Weapon, &.{ w_sword, w_axe, w_mace });
    const scores = try b.createVec(u32, &.{ 10, 20, 30, 40 });
    const node_ref = try b.createStruct(Node, .{ .coords = .{ 1, 2, 3 }, .tag = 7 });
    const label_ref = try b.createStr("potion");
    const bag = try b.createUnionVec(AnyItem, &.{
        .init(.weapon, w_axe),
        .init(.node, node_ref),
        .init(.text, label_ref),
    });

    const inv = try b.createBytesAligned(&.{ 9, 8, 7 }, fieldForceAlign(Monster, "inventory"));
    const nested_bytes = try b.createBytes(nested_b.finishedBytes());
    const empty_child = try b.createTable(EmptyTable, .{});
    const dep_child = try b.createTable(DeprecatedOnly, .{});
    const name = try b.createStr("Orc");

    const root = try b.createTable(Monster, .{
        .pos = .{ .coords = .{ 10, 20, 30 }, .tag = 4 },
        .hp = 150,
        .opt_shield = 0,
        .name = name,
        .inventory = inv,
        .scores = scores,
        .weapons = weapons,
        .equipped = .init(.node, node_ref),
        .bag = bag,
        .nested_weapon = nested_bytes,
        .name_hash = hashField(Monster, .name_hash, "Orc"),
        .empty_child = empty_child,
        .dep_child = dep_child,
    });
    try b.finishTableSizePrefixed(Monster, root);

    // Verify size-prefixed buffer and truncated rejection.
    const framed = b.finishedBytes();
    try std.testing.expectError(error.OutOfBounds, openVerifiedSizePrefixed(Monster, framed[0 .. framed.len - 1]));
    const m = try openVerifiedSizePrefixed(Monster, framed);

    try std.testing.expectEqual(@as(i16, 150), m.get(.hp));
    try std.testing.expectEqual(@as(?i16, 0), m.get(.opt_shield));
    try std.testing.expectEqualStrings("Orc", m.get(.name).?);
    try std.testing.expectEqualSlices(u8, &.{ 9, 8, 7 }, m.get(.inventory).?);
    try std.testing.expect(m.get(.perms).has(.Read));
    try std.testing.expect(m.get(.perms).has(.Exec));
    try std.testing.expect(!m.get(.perms).has(.Write));
    try std.testing.expectEqual(fnv1a_32("Orc"), m.get(.name_hash));

    // Bulk numeric vector + iterator + asSlice.
    const svec = m.get(.scores).?;
    try std.testing.expectEqual(@as(u32, 10), svec.first().?);
    try std.testing.expectEqual(@as(u32, 40), svec.last().?);
    if (comptime builtin.cpu.arch.endian() == .little) {
        const sl = svec.asSlice();
        try std.testing.expectEqual(@as(usize, 4), sl.len);
        try std.testing.expectEqual(@as(u32, 30), sl[2]);
    }
    var sum: u32 = 0;
    var sit = svec.iterator();
    while (sit.next()) |v| sum += v;
    try std.testing.expectEqual(@as(u32, 100), sum);

    // Binary-search key lookup on auto-sorted vector.
    const wvec = m.get(.weapons).?;
    try std.testing.expectEqualStrings("Axe", wvec.at(0).get(.name).?);
    try std.testing.expectEqualStrings("Mace", wvec.at(1).get(.name).?);
    try std.testing.expectEqualStrings("Sword", wvec.at(2).get(.name).?);
    try std.testing.expectEqual(@as(i16, 30), lookupByKey(Weapon, wvec, "Mace").?.get(.damage));
    try std.testing.expect(lookupByKey(Weapon, wvec, "Bow") == null);

    // Non-table unions & nested FlatBuffer.
    try std.testing.expectEqual(AnyItemTag.node, m.getUnionType(.equipped));
    try std.testing.expectEqual(@as(u8, 7), m.get(.equipped).?.node.get(.tag));
    const uvec = m.get(.bag).?;
    try std.testing.expectEqualStrings("potion", uvec.at(2).?.text);
    const nw = (try m.getNestedVerified(.nested_weapon)).?;
    try std.testing.expectEqualStrings("Dagger", nw.get(.name).?);

    // JSON dump (with bit_flags, hex bytes, unions, and defaults).
    const json = try toJsonAlloc(Monster, gpa, m, .{ .pretty = true, .emit_defaults = true });
    defer gpa.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"name\": \"Orc\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"inventory\": \"0x090807\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"perms\": \"Read | Exec\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"equipped_type\": \"node\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"bag_type\": [\"weapon\", \"node\", \"text\"]") != null);

    // In-place mutation on mutable copy of payload.
    const mut_buf = try gpa.dupe(u8, framed[4..]);
    defer gpa.free(mut_buf);
    const mv = try openMutVerified(Monster, mut_buf);
    try std.testing.expect(mv.set(.hp, 999));
    try std.testing.expect(!mv.set(.perms, .Write)); // omitted default -> cannot mutate in place
    mv.getMutStruct(.pos).?.set(.tag, 42);
    mv.getMutBytes(.inventory).?[0] = 0x55;
    try std.testing.expectEqual(@as(i16, 999), mv.get(.hp));
    try std.testing.expectEqual(@as(u8, 42), mv.get(.pos).?.get(.tag));
    try std.testing.expectEqual(@as(u8, 0x55), mv.get(.inventory).?[0]);

    // Hash-indexed vtable dedup across many distinct shapes + reset reuse.
    b.reset();
    const ManyFields = struct {
        a: i32 = 0,
        b: i32 = 0,
        c: i32 = 0,
        d: i32 = 0,
        e: i32 = 0,
        pub const _fbs = .{ .kind = .table };
    };
    for (0..32) |mask| {
        _ = try b.createTable(ManyFields, .{
            .a = if ((mask & 1) != 0) 1 else 0,
            .b = if ((mask & 2) != 0) 1 else 0,
            .c = if ((mask & 4) != 0) 1 else 0,
            .d = if ((mask & 8) != 0) 1 else 0,
            .e = if ((mask & 16) != 0) 1 else 0,
        });
    }
    try std.testing.expectEqual(@as(usize, 32), b.vtables.items.len);
    // Repeat an existing shape -> must deduplicate.
    _ = try b.createTable(ManyFields, .{ .a = 7, .c = 9, .e = 11 });
    try std.testing.expectEqual(@as(usize, 32), b.vtables.items.len);

    // createBytesFor, createVecFor, and zero-alloc dumpJson writer.
    const AutoAlignTbl = struct {
        data: Bytes = .none,
        nums: Vec(u16) = .none,
        pub const _fbs = .{
            .kind = .table,
            .force_align = .{ .data = 16, .nums = 16 },
        };
    };
    b.reset();
    const d_off = try b.createBytesFor(AutoAlignTbl, .data, &.{ 1, 2, 3 });
    const n_off = try b.createVecFor(AutoAlignTbl, .nums, &.{ 100, 200 });
    const aa_root = try b.createTable(AutoAlignTbl, .{ .data = d_off, .nums = n_off });
    try b.finishTable(AutoAlignTbl, aa_root);

    const aa_view = try openVerifiedNoId(AutoAlignTbl, b.finishedBytes());
    const start_d = @intFromPtr(aa_view.get(.data).?.ptr) - @intFromPtr(b.finishedBytes().ptr);
    try std.testing.expectEqual(@as(usize, 0), start_d % 16);

    const BufWriter = struct {
        gpa: std.mem.Allocator,
        buf: std.ArrayList(u8) = .empty,
        pub fn writeAll(self: *@This(), s: []const u8) !void {
            try self.buf.appendSlice(self.gpa, s);
        }
        pub fn print(self: *@This(), comptime fmt: []const u8, args: anytype) !void {
            const tmp = try self.gpa.print(fmt, args);
            defer self.gpa.free(tmp);
            try self.buf.appendSlice(self.gpa, tmp);
        }
    };
    var bw: BufWriter = .{ .gpa = gpa };
    defer bw.buf.deinit(gpa);
    try dumpJson(AutoAlignTbl, aa_view, &bw, .{ .bytes_format = .array });
    try std.testing.expectEqualStrings("{\"data\":[1,2,3],\"nums\":[100,200]}", bw.buf.items);

    // Forward-compatible unknown union tag in UnionVector + max_depth in dumpStructJsonW.
    b.reset();
    const fwd_bag = try b.createUnionVec(AnyItem, &.{
        .{ .tag = 42, .off = 0 },
        .init(.text, try b.createStr("ok")),
    });
    const fwd_m = try b.createTable(Monster, .{
        .pos = .{ .coords = .{ 1, 2, 3 }, .tag = 5 },
        .name = try b.createStr("Fwd"),
        .bag = fwd_bag,
    });
    try b.finishTable(Monster, fwd_m);
    const fwd_view = try openVerified(Monster, b.finishedBytes());
    try std.testing.expect(fwd_view.get(.bag).?.at(0) == null);
    const fwd_json = try toJsonAlloc(Monster, gpa, fwd_view, .{});
    defer gpa.free(fwd_json);
    try std.testing.expect(std.mem.indexOf(u8, fwd_json, "\"bag_type\":[42,\"text\"]") != null);
    try std.testing.expect(std.mem.indexOf(u8, fwd_json, "\"bag\":[null,\"ok\"]") != null);

    // Struct depth guard in dumpStructJsonW
    const shallow_json = try toJsonAlloc(Monster, gpa, fwd_view, .{ .max_depth = 1 });
    defer gpa.free(shallow_json);
    try std.testing.expect(std.mem.indexOf(u8, shallow_json, "\"pos\":null") != null);
}
