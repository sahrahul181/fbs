const std = @import("std");

const TokenKind = enum {
    ident,
    string,
    number,
    lbrace,
    rbrace,
    lbracket,
    rbracket,
    lparen,
    rparen,
    colon,
    semicolon,
    comma,
    eq,
    dot,
    eof,
};

const Token = struct {
    kind: TokenKind,
    lexeme: []const u8,
    line: u32,
};

const Lexer = struct {
    arena: std.mem.Allocator,
    src: []const u8,
    pos: usize = 0,
    line: u32 = 1,

    fn skipTrivia(self: *Lexer) !void {
        while (self.pos < self.src.len) {
            const c = self.src[self.pos];
            if (c == ' ' or c == '\t' or c == '\r') {
                self.pos += 1;
            } else if (c == '\n') {
                self.pos += 1;
                self.line += 1;
            } else if (c == '/' and self.pos + 1 < self.src.len and self.src[self.pos + 1] == '/') {
                self.pos += 2;
                while (self.pos < self.src.len and self.src[self.pos] != '\n') self.pos += 1;
            } else if (c == '/' and self.pos + 1 < self.src.len and self.src[self.pos + 1] == '*') {
                self.pos += 2;
                var closed = false;
                while (self.pos + 1 < self.src.len) {
                    if (self.src[self.pos] == '\n') self.line += 1;
                    if (self.src[self.pos] == '*' and self.src[self.pos + 1] == '/') {
                        self.pos += 2;
                        closed = true;
                        break;
                    }
                    self.pos += 1;
                }
                if (!closed) return error.UnterminatedComment;
            } else {
                break;
            }
        }
    }

    fn hexDigit(c: u8) ?u8 {
        if (c >= '0' and c <= '9') return c - '0';
        if (c >= 'a' and c <= 'f') return c - 'a' + 10;
        if (c >= 'A' and c <= 'F') return c - 'A' + 10;
        return null;
    }

    fn lexString(self: *Lexer, line: u32) !Token {
        self.pos += 1; // skip opening '"'
        const str_start = self.pos;
        var has_escape = false;
        while (self.pos < self.src.len and self.src[self.pos] != '"') {
            if (self.src[self.pos] == '\n') self.line += 1;
            if (self.src[self.pos] == '\\') {
                has_escape = true;
                self.pos += 1;
                if (self.pos >= self.src.len) return error.UnterminatedString;
            }
            self.pos += 1;
        }
        if (self.pos >= self.src.len) return error.UnterminatedString;
        const raw = self.src[str_start..self.pos];
        self.pos += 1; // skip closing '"'

        if (!has_escape) {
            return .{ .kind = .string, .lexeme = raw, .line = line };
        }

        var decoded: std.ArrayList(u8) = .empty;
        var i: usize = 0;
        while (i < raw.len) : (i += 1) {
            if (raw[i] != '\\') {
                try decoded.append(self.arena, raw[i]);
                continue;
            }
            i += 1;
            if (i >= raw.len) return error.InvalidEscapeSequence;
            switch (raw[i]) {
                'n' => try decoded.append(self.arena, '\n'),
                'r' => try decoded.append(self.arena, '\r'),
                't' => try decoded.append(self.arena, '\t'),
                '0' => try decoded.append(self.arena, 0),
                '\\' => try decoded.append(self.arena, '\\'),
                '"' => try decoded.append(self.arena, '"'),
                '\'' => try decoded.append(self.arena, '\''),
                'x' => {
                    if (i + 2 >= raw.len) return error.InvalidEscapeSequence;
                    const hi = hexDigit(raw[i + 1]) orelse return error.InvalidEscapeSequence;
                    const lo = hexDigit(raw[i + 2]) orelse return error.InvalidEscapeSequence;
                    try decoded.append(self.arena, (hi << 4) | lo);
                    i += 2;
                },
                else => |other| try decoded.append(self.arena, other),
            }
        }
        return .{ .kind = .string, .lexeme = try decoded.toOwnedSlice(self.arena), .line = line };
    }

    fn next(self: *Lexer) !Token {
        try self.skipTrivia();
        if (self.pos >= self.src.len) return .{ .kind = .eof, .lexeme = "", .line = self.line };

        const start = self.pos;
        const line = self.line;
        const c = self.src[self.pos];

        switch (c) {
            '{' => {
                self.pos += 1;
                return .{ .kind = .lbrace, .lexeme = "{", .line = line };
            },
            '}' => {
                self.pos += 1;
                return .{ .kind = .rbrace, .lexeme = "}", .line = line };
            },
            '[' => {
                self.pos += 1;
                return .{ .kind = .lbracket, .lexeme = "[", .line = line };
            },
            ']' => {
                self.pos += 1;
                return .{ .kind = .rbracket, .lexeme = "]", .line = line };
            },
            '(' => {
                self.pos += 1;
                return .{ .kind = .lparen, .lexeme = "(", .line = line };
            },
            ')' => {
                self.pos += 1;
                return .{ .kind = .rparen, .lexeme = ")", .line = line };
            },
            ':' => {
                self.pos += 1;
                return .{ .kind = .colon, .lexeme = ":", .line = line };
            },
            ';' => {
                self.pos += 1;
                return .{ .kind = .semicolon, .lexeme = ";", .line = line };
            },
            ',' => {
                self.pos += 1;
                return .{ .kind = .comma, .lexeme = ",", .line = line };
            },
            '=' => {
                self.pos += 1;
                return .{ .kind = .eq, .lexeme = "=", .line = line };
            },
            '.' => {
                self.pos += 1;
                return .{ .kind = .dot, .lexeme = ".", .line = line };
            },
            '"' => return self.lexString(line),
            else => {},
        }

        if (std.ascii.isAlphabetic(c) or c == '_') {
            while (self.pos < self.src.len and (std.ascii.isAlphanumeric(self.src[self.pos]) or self.src[self.pos] == '_')) {
                self.pos += 1;
            }
            return .{ .kind = .ident, .lexeme = self.src[start..self.pos], .line = line };
        }

        if (std.ascii.isDigit(c) or c == '-' or c == '+') {
            self.pos += 1;
            while (self.pos < self.src.len) {
                const ch = self.src[self.pos];
                if (std.ascii.isAlphanumeric(ch) or ch == '.' or ch == '+' or ch == '-' or ch == '_') {
                    self.pos += 1;
                } else break;
            }
            return .{ .kind = .number, .lexeme = self.src[start..self.pos], .line = line };
        }

        return error.UnexpectedCharacter;
    }
};

const ScalarInfo = struct {
    zig_type: []const u8,
    size: usize,
    align_bytes: usize,
    default_lit: []const u8,
    is_float: bool = false,
    is_bool: bool = false,
};

fn lookupScalar(name: []const u8) ?ScalarInfo {
    const map = .{
        .{ "bool", ScalarInfo{ .zig_type = "bool", .size = 1, .align_bytes = 1, .default_lit = "false", .is_bool = true } },
        .{ "byte", ScalarInfo{ .zig_type = "i8", .size = 1, .align_bytes = 1, .default_lit = "0" } },
        .{ "int8", ScalarInfo{ .zig_type = "i8", .size = 1, .align_bytes = 1, .default_lit = "0" } },
        .{ "ubyte", ScalarInfo{ .zig_type = "u8", .size = 1, .align_bytes = 1, .default_lit = "0" } },
        .{ "uint8", ScalarInfo{ .zig_type = "u8", .size = 1, .align_bytes = 1, .default_lit = "0" } },
        .{ "short", ScalarInfo{ .zig_type = "i16", .size = 2, .align_bytes = 2, .default_lit = "0" } },
        .{ "int16", ScalarInfo{ .zig_type = "i16", .size = 2, .align_bytes = 2, .default_lit = "0" } },
        .{ "ushort", ScalarInfo{ .zig_type = "u16", .size = 2, .align_bytes = 2, .default_lit = "0" } },
        .{ "uint16", ScalarInfo{ .zig_type = "u16", .size = 2, .align_bytes = 2, .default_lit = "0" } },
        .{ "int", ScalarInfo{ .zig_type = "i32", .size = 4, .align_bytes = 4, .default_lit = "0" } },
        .{ "int32", ScalarInfo{ .zig_type = "i32", .size = 4, .align_bytes = 4, .default_lit = "0" } },
        .{ "uint", ScalarInfo{ .zig_type = "u32", .size = 4, .align_bytes = 4, .default_lit = "0" } },
        .{ "uint32", ScalarInfo{ .zig_type = "u32", .size = 4, .align_bytes = 4, .default_lit = "0" } },
        .{ "long", ScalarInfo{ .zig_type = "i64", .size = 8, .align_bytes = 8, .default_lit = "0" } },
        .{ "int64", ScalarInfo{ .zig_type = "i64", .size = 8, .align_bytes = 8, .default_lit = "0" } },
        .{ "ulong", ScalarInfo{ .zig_type = "u64", .size = 8, .align_bytes = 8, .default_lit = "0" } },
        .{ "uint64", ScalarInfo{ .zig_type = "u64", .size = 8, .align_bytes = 8, .default_lit = "0" } },
        .{ "float", ScalarInfo{ .zig_type = "f32", .size = 4, .align_bytes = 4, .default_lit = "0", .is_float = true } },
        .{ "float32", ScalarInfo{ .zig_type = "f32", .size = 4, .align_bytes = 4, .default_lit = "0", .is_float = true } },
        .{ "double", ScalarInfo{ .zig_type = "f64", .size = 8, .align_bytes = 8, .default_lit = "0", .is_float = true } },
        .{ "float64", ScalarInfo{ .zig_type = "f64", .size = 8, .align_bytes = 8, .default_lit = "0", .is_float = true } },
    };
    inline for (map) |entry| {
        if (std.mem.eql(u8, name, entry[0])) return entry[1];
    }
    return null;
}

const EnumVariant = struct {
    name: []const u8,
    value: i128,
};

const EnumDecl = struct {
    name: []const u8,
    namespace: []const u8,
    fqn: []const u8,
    zig_path: []const u8,
    base_type: ScalarInfo,
    is_bit_flags: bool,
    variants: []EnumVariant,
};

const UnionVariantKind = enum { table, @"struct", string };

const UnionVariant = struct {
    alias: []const u8,
    type_name: []const u8,
    value: u8,
    resolved_kind: UnionVariantKind = .table,
    resolved_zig_type: []const u8 = "",
};

const UnionDecl = struct {
    name: []const u8,
    namespace: []const u8,
    fqn: []const u8,
    zig_path: []const u8,
    variants: []UnionVariant,
};

const ResolvedType = union(enum) {
    unresolved,
    scalar: ScalarInfo,
    string,
    @"enum": usize,
    @"struct": usize,
    table: usize,
    @"union": usize,
};

const FieldDecl = struct {
    name: []const u8,
    type_name: []const u8,
    is_vector: bool,
    fixed_len: ?usize = null,
    default_raw: ?[]const u8 = null,
    default_kind: TokenKind = .eof,
    explicit_id: ?u16 = null,
    required: bool = false,
    deprecated: bool = false,
    is_key: bool = false,
    is_flexbuffer: bool = false,
    force_align: ?usize = null,
    hash_algo: ?[]const u8 = null,
    nested_flatbuffer: ?[]const u8 = null,
    // Resolved metadata
    resolved_type: ResolvedType = .unresolved,
    nested_table_idx: ?usize = null,
    is_optional_scalar: bool = false,
    slot_id: u16 = 0,
    struct_offset: usize = 0,
};

const StructDecl = struct {
    name: []const u8,
    namespace: []const u8,
    fqn: []const u8,
    zig_path: []const u8,
    fields: []FieldDecl,
    force_align: ?usize = null,
    byte_size: usize = 0,
    alignment: usize = 1,
    laid_out: bool = false,
};

const TableDecl = struct {
    name: []const u8,
    namespace: []const u8,
    fqn: []const u8,
    zig_path: []const u8,
    fields: []FieldDecl,
    total_slots: usize = 0,
};

const RpcMethodDecl = struct {
    name: []const u8,
    req_type_name: []const u8,
    resp_type_name: []const u8,
    streaming: []const u8 = "none",
    idempotent: bool = false,
    req_zig_path: []const u8 = "",
    resp_zig_path: []const u8 = "",
};

const RpcServiceDecl = struct {
    name: []const u8,
    namespace: []const u8,
    fqn: []const u8,
    zig_path: []const u8,
    methods: []RpcMethodDecl,
};

const Schema = struct {
    namespace: ?[]const u8 = null,
    file_identifier: ?[]const u8 = null,
    root_type_raw: ?[]const u8 = null,
    root_type_ns: []const u8 = "",
    root_type_table_idx: ?usize = null,
    enums: std.ArrayList(EnumDecl) = .empty,
    unions: std.ArrayList(UnionDecl) = .empty,
    structs: std.ArrayList(StructDecl) = .empty,
    tables: std.ArrayList(TableDecl) = .empty,
    rpc_services: std.ArrayList(RpcServiceDecl) = .empty,

    fn findByFqn(self: *const Schema, fqn: []const u8) ?ResolvedType {
        for (self.enums.items, 0..) |e, i| if (std.mem.eql(u8, e.fqn, fqn)) return .{ .@"enum" = i };
        for (self.unions.items, 0..) |u, i| if (std.mem.eql(u8, u.fqn, fqn)) return .{ .@"union" = i };
        for (self.structs.items, 0..) |s, i| if (std.mem.eql(u8, s.fqn, fqn)) return .{ .@"struct" = i };
        for (self.tables.items, 0..) |t, i| if (std.mem.eql(u8, t.fqn, fqn)) return .{ .table = i };
        return null;
    }

    fn resolveType(self: *const Schema, arena: std.mem.Allocator, scope_ns: []const u8, raw_name: []const u8) !?ResolvedType {
        if (lookupScalar(raw_name)) |sc| return .{ .scalar = sc };
        if (std.mem.eql(u8, raw_name, "string")) return .string;

        // Walk from innermost enclosing namespace outward (FlatBuffers / C++ scoping rules).
        var cur_ns = scope_ns;
        while (cur_ns.len > 0) {
            const candidate = try arena.print("{s}.{s}", .{ cur_ns, raw_name });
            if (self.findByFqn(candidate)) |found| return found;
            if (std.mem.lastIndexOfScalar(u8, cur_ns, '.')) |dot| {
                cur_ns = cur_ns[0..dot];
            } else {
                cur_ns = "";
            }
        }
        return self.findByFqn(raw_name);
    }
};

fn shortName(qualified: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, qualified, '.')) |dot| {
        return qualified[dot + 1 ..];
    }
    return qualified;
}

fn makeFqn(arena: std.mem.Allocator, ns: []const u8, name: []const u8) ![]const u8 {
    if (ns.len == 0) return name;
    return arena.print("{s}.{s}", .{ ns, name });
}

fn makeZigPath(arena: std.mem.Allocator, ns: []const u8, name: []const u8) ![]const u8 {
    if (ns.len == 0) return arena.print("_root.{s}", .{name});
    return arena.print("_root.{s}.{s}", .{ ns, name });
}

fn isPowerOfTwo(v: usize) bool {
    return v > 0 and (v & (v - 1)) == 0;
}

const Parser = struct {
    arena: std.mem.Allocator,
    tokens: []const Token,
    idx: usize = 0,
    current_ns: []const u8 = "",

    fn peek(self: *const Parser) Token {
        return self.tokens[self.idx];
    }

    fn advance(self: *Parser) Token {
        const t = self.tokens[self.idx];
        if (self.idx + 1 < self.tokens.len) self.idx += 1;
        return t;
    }

    fn expect(self: *Parser, kind: TokenKind) !Token {
        const t = self.advance();
        if (t.kind != kind) return error.UnexpectedToken;
        return t;
    }

    fn skipOptionalSemicolon(self: *Parser) void {
        if (self.peek().kind == .semicolon) _ = self.advance();
    }

    fn parseQualifiedName(self: *Parser) ![]const u8 {
        const first = (try self.expect(.ident)).lexeme;
        if (self.peek().kind != .dot) return first;
        var parts: std.ArrayList(u8) = .empty;
        try parts.appendSlice(self.arena, first);
        while (self.peek().kind == .dot) {
            _ = self.advance();
            try parts.append(self.arena, '.');
            try parts.appendSlice(self.arena, (try self.expect(.ident)).lexeme);
        }
        return parts.toOwnedSlice(self.arena);
    }

    const Attrs = struct {
        explicit_id: ?u16 = null,
        required: bool = false,
        deprecated: bool = false,
        bit_flags: bool = false,
        key: bool = false,
        flexbuffer: bool = false,
        force_align: ?usize = null,
        hash_algo: ?[]const u8 = null,
        nested_flatbuffer: ?[]const u8 = null,
        streaming: ?[]const u8 = null,
        idempotent: bool = false,
    };

    fn parseAttrs(self: *Parser) !Attrs {
        var attrs: Attrs = .{};
        if (self.peek().kind != .lparen) return attrs;
        _ = self.advance();
        while (self.peek().kind != .rparen and self.peek().kind != .eof) {
            const key = (try self.expect(.ident)).lexeme;
            if (self.peek().kind == .colon) {
                _ = self.advance();
                const val = if (self.peek().kind == .ident)
                    try self.parseQualifiedName()
                else
                    self.advance().lexeme;
                if (std.mem.eql(u8, key, "id")) {
                    attrs.explicit_id = try std.fmt.parseInt(u16, val, 0);
                } else if (std.mem.eql(u8, key, "force_align")) {
                    const fa = try std.fmt.parseInt(usize, val, 0);
                    if (!isPowerOfTwo(fa)) return error.InvalidForceAlign;
                    attrs.force_align = fa;
                } else if (std.mem.eql(u8, key, "hash")) {
                    attrs.hash_algo = val;
                } else if (std.mem.eql(u8, key, "nested_flatbuffer")) {
                    attrs.nested_flatbuffer = val;
                } else if (std.mem.eql(u8, key, "streaming")) {
                    attrs.streaming = val;
                }
            } else {
                if (std.mem.eql(u8, key, "required")) attrs.required = true;
                if (std.mem.eql(u8, key, "deprecated")) attrs.deprecated = true;
                if (std.mem.eql(u8, key, "bit_flags")) attrs.bit_flags = true;
                if (std.mem.eql(u8, key, "key")) attrs.key = true;
                if (std.mem.eql(u8, key, "flexbuffer")) attrs.flexbuffer = true;
                if (std.mem.eql(u8, key, "idempotent")) attrs.idempotent = true;
            }
            if (self.peek().kind == .comma) _ = self.advance();
        }
        _ = try self.expect(.rparen);
        return attrs;
    }

    fn parseEnum(self: *Parser) !EnumDecl {
        const name = (try self.expect(.ident)).lexeme;
        var base = lookupScalar("int").?;
        if (self.peek().kind == .colon) {
            _ = self.advance();
            const bname = (try self.expect(.ident)).lexeme;
            base = lookupScalar(bname) orelse return error.InvalidEnumBase;
        }
        const attrs = try self.parseAttrs();
        _ = try self.expect(.lbrace);

        var variants: std.ArrayList(EnumVariant) = .empty;
        var next_val: i128 = 0;
        const max_bits: i128 = @intCast(base.size * 8);

        while (self.peek().kind != .rbrace and self.peek().kind != .eof) {
            const vname = (try self.expect(.ident)).lexeme;
            var raw_val = next_val;
            if (self.peek().kind == .eq) {
                _ = self.advance();
                const num = try self.expect(.number);
                raw_val = try std.fmt.parseInt(i128, num.lexeme, 0);
            }
            const emitted_val: i128 = if (attrs.bit_flags) blk: {
                if (raw_val < 0 or raw_val >= max_bits) return error.BitFlagOverflow;
                const shift: u7 = @intCast(raw_val);
                break :blk @as(i128, 1) << shift;
            } else raw_val;

            try variants.append(self.arena, .{ .name = vname, .value = emitted_val });
            next_val = raw_val + 1;
            if (self.peek().kind == .comma) _ = self.advance();
        }
        _ = try self.expect(.rbrace);
        self.skipOptionalSemicolon();

        return .{
            .name = name,
            .namespace = self.current_ns,
            .fqn = try makeFqn(self.arena, self.current_ns, name),
            .zig_path = try makeZigPath(self.arena, self.current_ns, name),
            .base_type = base,
            .is_bit_flags = attrs.bit_flags,
            .variants = try variants.toOwnedSlice(self.arena),
        };
    }

    fn parseUnion(self: *Parser) !UnionDecl {
        const name = (try self.expect(.ident)).lexeme;
        _ = try self.parseAttrs();
        _ = try self.expect(.lbrace);

        var variants: std.ArrayList(UnionVariant) = .empty;
        var next_val: u8 = 1;
        while (self.peek().kind != .rbrace and self.peek().kind != .eof) {
            const first = try self.parseQualifiedName();
            var alias = shortName(first);
            var tname = first;
            if (self.peek().kind == .colon) {
                _ = self.advance();
                alias = first;
                tname = try self.parseQualifiedName();
            }
            var val: u8 = next_val;
            if (self.peek().kind == .eq) {
                _ = self.advance();
                const num = try self.expect(.number);
                val = try std.fmt.parseInt(u8, num.lexeme, 0);
            }
            if (val == 0 and std.mem.eql(u8, alias, "NONE")) {
                next_val = 1;
            } else {
                if (val == 0) return error.InvalidUnionVariantValue;
                try variants.append(self.arena, .{
                    .alias = alias,
                    .type_name = tname,
                    .value = val,
                });
                next_val = val +| 1;
            }
            if (self.peek().kind == .comma) _ = self.advance();
        }
        _ = try self.expect(.rbrace);
        self.skipOptionalSemicolon();

        return .{
            .name = name,
            .namespace = self.current_ns,
            .fqn = try makeFqn(self.arena, self.current_ns, name),
            .zig_path = try makeZigPath(self.arena, self.current_ns, name),
            .variants = try variants.toOwnedSlice(self.arena),
        };
    }

    fn parseFields(self: *Parser) ![]FieldDecl {
        _ = try self.expect(.lbrace);
        var fields: std.ArrayList(FieldDecl) = .empty;
        while (self.peek().kind != .rbrace and self.peek().kind != .eof) {
            const fname = (try self.expect(.ident)).lexeme;
            _ = try self.expect(.colon);
            var is_vec = false;
            var fixed_len: ?usize = null;
            var tname: []const u8 = undefined;
            if (self.peek().kind == .lbracket) {
                _ = self.advance();
                tname = try self.parseQualifiedName();
                if (self.peek().kind == .colon) {
                    _ = self.advance();
                    const len_tok = try self.expect(.number);
                    const n = try std.fmt.parseInt(usize, len_tok.lexeme, 0);
                    if (n == 0) return error.InvalidFixedArrayLength;
                    fixed_len = n;
                } else {
                    is_vec = true;
                }
                _ = try self.expect(.rbracket);
            } else {
                tname = try self.parseQualifiedName();
            }

            var default_raw: ?[]const u8 = null;
            var default_kind: TokenKind = .eof;
            if (self.peek().kind == .eq) {
                _ = self.advance();
                const tok = self.advance();
                default_raw = tok.lexeme;
                default_kind = tok.kind;
            }
            const attrs = try self.parseAttrs();
            _ = try self.expect(.semicolon);

            try fields.append(self.arena, .{
                .name = fname,
                .type_name = tname,
                .is_vector = is_vec,
                .fixed_len = fixed_len,
                .default_raw = default_raw,
                .default_kind = default_kind,
                .explicit_id = attrs.explicit_id,
                .required = attrs.required,
                .deprecated = attrs.deprecated,
                .is_key = attrs.key,
                .is_flexbuffer = attrs.flexbuffer,
                .force_align = attrs.force_align,
                .hash_algo = attrs.hash_algo,
                .nested_flatbuffer = attrs.nested_flatbuffer,
            });
        }
        _ = try self.expect(.rbrace);
        self.skipOptionalSemicolon();
        return fields.toOwnedSlice(self.arena);
    }

    fn parseRpcService(self: *Parser) !RpcServiceDecl {
        const name = (try self.expect(.ident)).lexeme;
        _ = try self.parseAttrs();
        _ = try self.expect(.lbrace);

        var methods: std.ArrayList(RpcMethodDecl) = .empty;
        while (self.peek().kind != .rbrace and self.peek().kind != .eof) {
            const mname = (try self.expect(.ident)).lexeme;
            _ = try self.expect(.lparen);
            const req = try self.parseQualifiedName();
            _ = try self.expect(.rparen);
            _ = try self.expect(.colon);
            const resp = try self.parseQualifiedName();
            const attrs = try self.parseAttrs();
            _ = try self.expect(.semicolon);
            try methods.append(self.arena, .{
                .name = mname,
                .req_type_name = req,
                .resp_type_name = resp,
                .streaming = attrs.streaming orelse "none",
                .idempotent = attrs.idempotent,
            });
        }
        _ = try self.expect(.rbrace);
        self.skipOptionalSemicolon();

        return .{
            .name = name,
            .namespace = self.current_ns,
            .fqn = try makeFqn(self.arena, self.current_ns, name),
            .zig_path = try makeZigPath(self.arena, self.current_ns, name),
            .methods = try methods.toOwnedSlice(self.arena),
        };
    }

    fn parseFileInto(self: *Parser, schema: *Schema, includes: *std.ArrayList([]const u8), is_main: bool) !void {
        while (self.peek().kind != .eof) {
            const kw = (try self.expect(.ident)).lexeme;
            if (std.mem.eql(u8, kw, "include")) {
                const inc = (try self.expect(.string)).lexeme;
                _ = try self.expect(.semicolon);
                try includes.append(self.arena, inc);
            } else if (std.mem.eql(u8, kw, "namespace")) {
                const ns = try self.parseQualifiedName();
                _ = try self.expect(.semicolon);
                self.current_ns = ns;
                if (is_main) schema.namespace = ns;
            } else if (std.mem.eql(u8, kw, "file_identifier")) {
                const fid = (try self.expect(.string)).lexeme;
                _ = try self.expect(.semicolon);
                if (is_main or schema.file_identifier == null) schema.file_identifier = fid;
            } else if (std.mem.eql(u8, kw, "file_extension") or std.mem.eql(u8, kw, "attribute")) {
                _ = self.advance();
                _ = try self.expect(.semicolon);
            } else if (std.mem.eql(u8, kw, "root_type")) {
                const rt_name = try self.parseQualifiedName();
                _ = try self.expect(.semicolon);
                if (is_main or schema.root_type_raw == null) {
                    schema.root_type_raw = rt_name;
                    schema.root_type_ns = self.current_ns;
                }
            } else if (std.mem.eql(u8, kw, "enum")) {
                try schema.enums.append(self.arena, try self.parseEnum());
            } else if (std.mem.eql(u8, kw, "union")) {
                try schema.unions.append(self.arena, try self.parseUnion());
            } else if (std.mem.eql(u8, kw, "struct")) {
                const name = (try self.expect(.ident)).lexeme;
                const attrs = try self.parseAttrs();
                const fields = try self.parseFields();
                try schema.structs.append(self.arena, .{
                    .name = name,
                    .namespace = self.current_ns,
                    .fqn = try makeFqn(self.arena, self.current_ns, name),
                    .zig_path = try makeZigPath(self.arena, self.current_ns, name),
                    .fields = fields,
                    .force_align = attrs.force_align,
                });
            } else if (std.mem.eql(u8, kw, "table")) {
                const name = (try self.expect(.ident)).lexeme;
                _ = try self.parseAttrs();
                const fields = try self.parseFields();
                try schema.tables.append(self.arena, .{
                    .name = name,
                    .namespace = self.current_ns,
                    .fqn = try makeFqn(self.arena, self.current_ns, name),
                    .zig_path = try makeZigPath(self.arena, self.current_ns, name),
                    .fields = fields,
                });
            } else if (std.mem.eql(u8, kw, "rpc_service")) {
                try schema.rpc_services.append(self.arena, try self.parseRpcService());
            } else {
                return error.UnknownTopLevelKeyword;
            }
        }
    }
};

fn alignUp(val: usize, alignment: usize) usize {
    return (val + alignment - 1) & ~(alignment - 1);
}

fn layoutStruct(schema: *Schema, arena: std.mem.Allocator, st_idx: usize, depth: usize) !void {
    if (schema.structs.items[st_idx].laid_out) return;
    if (depth > 32) return error.CyclicStruct;

    const st_ns = schema.structs.items[st_idx].namespace;
    const fields = schema.structs.items[st_idx].fields;
    var offset: usize = 0;
    var max_align: usize = 1;

    for (fields) |*f| {
        if (f.is_vector) return error.VectorInStructNotAllowed;
        const rtype = (try schema.resolveType(arena, st_ns, f.type_name)) orelse return error.InvalidStructFieldType;
        f.resolved_type = rtype;

        var elem_size: usize = 0;
        var elem_align: usize = 1;
        switch (rtype) {
            .scalar => |sc| {
                elem_size = sc.size;
                elem_align = sc.align_bytes;
            },
            .@"enum" => |ei| {
                const en = schema.enums.items[ei];
                elem_size = en.base_type.size;
                elem_align = en.base_type.align_bytes;
            },
            .@"struct" => |si| {
                try layoutStruct(schema, arena, si, depth + 1);
                elem_size = schema.structs.items[si].byte_size;
                elem_align = schema.structs.items[si].alignment;
            },
            else => return error.InvalidStructFieldType,
        }

        const count = f.fixed_len orelse 1;
        const fsize = elem_size * count;
        offset = alignUp(offset, elem_align);
        f.struct_offset = offset;
        offset += fsize;
        if (elem_align > max_align) max_align = elem_align;
    }

    if (schema.structs.items[st_idx].force_align) |fa| {
        if (fa > max_align) max_align = fa;
    }
    schema.structs.items[st_idx].alignment = max_align;
    schema.structs.items[st_idx].byte_size = alignUp(offset, max_align);
    schema.structs.items[st_idx].laid_out = true;
}

fn resolveSchema(schema: *Schema, arena: std.mem.Allocator) !void {
    for (0..schema.structs.items.len) |si| {
        try layoutStruct(schema, arena, si, 0);
    }

    // Resolve union variants (tables, structs, or strings).
    for (schema.unions.items) |*u| {
        for (u.variants) |*v| {
            const rtype = (try schema.resolveType(arena, u.namespace, v.type_name)) orelse return error.UnknownUnionVariantType;
            switch (rtype) {
                .table => |ti| {
                    v.resolved_kind = .table;
                    v.resolved_zig_type = schema.tables.items[ti].zig_path;
                },
                .@"struct" => |si| {
                    v.resolved_kind = .@"struct";
                    v.resolved_zig_type = schema.structs.items[si].zig_path;
                },
                .string => {
                    v.resolved_kind = .string;
                    v.resolved_zig_type = "[]const u8";
                },
                else => return error.InvalidUnionVariantType,
            }
        }
    }

    // Resolve table fields & vtable slots.
    for (schema.tables.items) |*tbl| {
        var next_id: u16 = 0;
        var max_slot: usize = 0;
        for (tbl.fields) |*f| {
            if (f.fixed_len != null) return error.FixedArrayInTableNotAllowed;
            const rtype = (try schema.resolveType(arena, tbl.namespace, f.type_name)) orelse return error.UnknownFieldType;
            f.resolved_type = rtype;

            if (f.default_raw) |def| {
                if (f.default_kind == .ident and std.mem.eql(u8, def, "null")) {
                    if (!f.is_vector and (rtype == .scalar or rtype == .@"enum")) {
                        f.is_optional_scalar = true;
                    } else {
                        return error.InvalidDefaultValue;
                    }
                }
            }

            if (f.nested_flatbuffer) |nf_name| {
                const nf_type = (try schema.resolveType(arena, tbl.namespace, nf_name)) orelse return error.UnknownFieldType;
                switch (nf_type) {
                    .table => |ti| f.nested_table_idx = ti,
                    else => return error.InvalidNestedFlatbufferType,
                }
            }

            const is_union = rtype == .@"union";
            if (f.explicit_id) |eid| {
                if (is_union and eid == 0) return error.InvalidUnionId;
                f.slot_id = if (is_union) eid - 1 else eid;
            } else {
                f.slot_id = next_id;
            }
            const slots_used: u16 = if (is_union) 2 else 1;
            next_id = f.slot_id + slots_used;
            if (next_id > max_slot) max_slot = next_id;
        }
        tbl.total_slots = max_slot;
    }

    // Resolve rpc_service request/response types.
    for (schema.rpc_services.items) |*svc| {
        for (svc.methods) |*m| {
            const req_t = (try schema.resolveType(arena, svc.namespace, m.req_type_name)) orelse return error.UnknownFieldType;
            const resp_t = (try schema.resolveType(arena, svc.namespace, m.resp_type_name)) orelse return error.UnknownFieldType;
            m.req_zig_path = switch (req_t) {
                .table => |ti| schema.tables.items[ti].zig_path,
                else => return error.InvalidRpcMessageType,
            };
            m.resp_zig_path = switch (resp_t) {
                .table => |ti| schema.tables.items[ti].zig_path,
                else => return error.InvalidRpcMessageType,
            };
        }
    }

    // Resolve root_type.
    if (schema.root_type_raw) |rt_raw| {
        const resolved = (try schema.resolveType(arena, schema.root_type_ns, rt_raw)) orelse return error.UnknownRootType;
        switch (resolved) {
            .table => |ti| schema.root_type_table_idx = ti,
            else => return error.InvalidRootType,
        }
    }
}

fn formatScalarDefault(arena: std.mem.Allocator, sc: ScalarInfo, raw_opt: ?[]const u8) ![]const u8 {
    const raw = raw_opt orelse return sc.default_lit;
    if (sc.is_bool) {
        if (std.mem.eql(u8, raw, "true") or std.mem.eql(u8, raw, "1")) return "true";
        if (std.mem.eql(u8, raw, "false") or std.mem.eql(u8, raw, "0")) return "false";
        return error.InvalidDefaultValue;
    }
    if (sc.is_float) {
        if (std.ascii.eqlIgnoreCase(raw, "inf") or std.ascii.eqlIgnoreCase(raw, "+inf") or
            std.ascii.eqlIgnoreCase(raw, "infinity") or std.ascii.eqlIgnoreCase(raw, "+infinity"))
        {
            return arena.print("std.math.inf({s})", .{sc.zig_type});
        }
        if (std.ascii.eqlIgnoreCase(raw, "-inf") or std.ascii.eqlIgnoreCase(raw, "-infinity")) {
            return arena.print("-std.math.inf({s})", .{sc.zig_type});
        }
        if (std.ascii.eqlIgnoreCase(raw, "nan") or std.ascii.eqlIgnoreCase(raw, "+nan") or std.ascii.eqlIgnoreCase(raw, "-nan")) {
            return arena.print("std.math.nan({s})", .{sc.zig_type});
        }
        var s = raw;
        if (s.len > 0 and s[0] == '+') s = s[1..];
        const is_hex = std.mem.startsWith(u8, s, "0x") or std.mem.startsWith(u8, s, "0X") or
            std.mem.startsWith(u8, s, "-0x") or std.mem.startsWith(u8, s, "-0X");
        if (!is_hex and s.len > 1 and (s[s.len - 1] == 'f' or s[s.len - 1] == 'F')) {
            s = s[0 .. s.len - 1];
        }
        return s;
    }
    // Integer scalar: strip leading '+' (invalid unary prefix in Zig literals).
    if (raw.len > 0 and raw[0] == '+') return raw[1..];
    return raw;
}

fn formatEnumDefault(arena: std.mem.Allocator, en: EnumDecl, f: FieldDecl) ![]const u8 {
    const raw = f.default_raw orelse return "@fromBackingInt(0)";
    if (f.default_kind == .number) {
        const s = if (raw.len > 0 and raw[0] == '+') raw[1..] else raw;
        return arena.print("@fromBackingInt({s})", .{s});
    }
    if (f.default_kind == .string and en.is_bit_flags) {
        var it = std.mem.tokenizeAny(u8, raw, " \t");
        var expr: std.ArrayList(u8) = .empty;
        var count: usize = 0;
        while (it.next()) |flag_name| {
            if (count > 0) try expr.appendSlice(arena, " | ");
            try expr.appendSlice(arena, try arena.print("@as({s}, @backingInt({s}.{s}))", .{
                en.base_type.zig_type, en.zig_path, flag_name,
            }));
            count += 1;
        }
        if (count == 0) return "@fromBackingInt(0)";
        return arena.print("@fromBackingInt({s})", .{expr.items});
    }
    return arena.print(".{s}", .{raw});
}

fn hashHelperFn(algo: []const u8) ?struct { fn_name: []const u8, ret_type: []const u8 } {
    if (std.mem.eql(u8, algo, "fnv1_32")) return .{ .fn_name = "fnv1_32", .ret_type = "u32" };
    if (std.mem.eql(u8, algo, "fnv1a_32")) return .{ .fn_name = "fnv1a_32", .ret_type = "u32" };
    if (std.mem.eql(u8, algo, "fnv1_64")) return .{ .fn_name = "fnv1_64", .ret_type = "u64" };
    if (std.mem.eql(u8, algo, "fnv1a_64")) return .{ .fn_name = "fnv1a_64", .ret_type = "u64" };
    return null;
}

fn rpcStreamingVariant(s: []const u8) []const u8 {
    if (std.mem.eql(u8, s, "client")) return ".client";
    if (std.mem.eql(u8, s, "server")) return ".server";
    if (std.mem.eql(u8, s, "bidi")) return ".bidi";
    return ".none";
}

const Emitter = struct {
    gpa: std.mem.Allocator,
    buf: std.ArrayList(u8) = .empty,
    indent: usize = 0,

    fn deinit(self: *Emitter) void {
        self.buf.deinit(self.gpa);
    }

    fn writeIndent(self: *Emitter) !void {
        for (0..self.indent) |_| try self.buf.appendSlice(self.gpa, "    ");
    }

    fn write(self: *Emitter, s: []const u8) !void {
        try self.buf.appendSlice(self.gpa, s);
    }

    fn line(self: *Emitter, s: []const u8) !void {
        try self.writeIndent();
        try self.write(s);
        try self.write("\n");
    }

    fn print(self: *Emitter, comptime fmt: []const u8, args: anytype) !void {
        const tmp = try self.gpa.print(fmt, args);
        defer self.gpa.free(tmp);
        try self.buf.appendSlice(self.gpa, tmp);
    }

    fn printLine(self: *Emitter, comptime fmt: []const u8, args: anytype) !void {
        try self.writeIndent();
        try self.print(fmt, args);
        try self.write("\n");
    }

    fn writeZigString(self: *Emitter, s: []const u8) !void {
        try self.write("\"");
        for (s) |c| {
            switch (c) {
                '"' => try self.write("\\\""),
                '\\' => try self.write("\\\\"),
                '\n' => try self.write("\\n"),
                '\r' => try self.write("\\r"),
                '\t' => try self.write("\\t"),
                else => {
                    if (c >= 0x20 and c < 0x7f) {
                        try self.buf.append(self.gpa, c);
                    } else {
                        try self.print("\\x{x:0>2}", .{c});
                    }
                },
            }
        }
        try self.write("\"");
    }

    fn writeIdent(self: *Emitter, name: []const u8) !void {
        const keywords = [_][]const u8{
            "align",    "and",         "anyframe", "anytype",  "asm",         "break",
            "catch",    "comptime",    "const",    "continue", "defer",       "else",
            "enum",     "errdefer",    "error",    "export",   "extern",      "false",
            "fn",       "for",         "if",       "inline",   "linksection", "noalias",
            "noreturn", "nosuspend",   "null",     "opaque",   "or",          "orelse",
            "packed",   "pub",         "resume",   "return",   "struct",      "suspend",
            "switch",   "test",        "true",     "try",      "type",        "undefined",
            "union",    "unreachable", "var",      "volatile", "while",
        };
        for (keywords) |kw| {
            if (std.mem.eql(u8, name, kw)) {
                try self.print("@\"{s}\"", .{name});
                return;
            }
        }
        try self.write(name);
    }
};

const NsNode = struct {
    name: []const u8,
    children: std.ArrayList(*NsNode) = .empty,
    enum_indices: std.ArrayList(usize) = .empty,
    union_indices: std.ArrayList(usize) = .empty,
    struct_indices: std.ArrayList(usize) = .empty,
    table_indices: std.ArrayList(usize) = .empty,
    rpc_indices: std.ArrayList(usize) = .empty,

    fn getOrCreatePath(self: *NsNode, arena: std.mem.Allocator, ns: []const u8) !*NsNode {
        if (ns.len == 0) return self;
        var cur = self;
        var it = std.mem.splitScalar(u8, ns, '.');
        while (it.next()) |seg| {
            var found: ?*NsNode = null;
            for (cur.children.items) |ch| {
                if (std.mem.eql(u8, ch.name, seg)) {
                    found = ch;
                    break;
                }
            }
            if (found) |ch| {
                cur = ch;
            } else {
                const node = try arena.create(NsNode);
                node.* = .{ .name = seg };
                try cur.children.append(arena, node);
                cur = node;
            }
        }
        return cur;
    }
};

fn emitEnum(out: *Emitter, en: EnumDecl) !void {
    try out.printLine("pub const {s} = enum({s}) {{", .{ en.name, en.base_type.zig_type });
    out.indent += 1;
    for (en.variants) |v| {
        try out.writeIndent();
        try out.writeIdent(v.name);
        try out.print(" = {d},\n", .{v.value});
    }
    try out.line("_,");
    if (en.is_bit_flags) {
        try out.write("\n");
        try out.line("pub const is_bit_flags = true;");
        try out.printLine("pub inline fn bits(self: @This()) {s} {{ return @backingInt(self); }}", .{en.base_type.zig_type});
        try out.line("pub inline fn merge(a: @This(), b: @This()) @This() { return @fromBackingInt(@backingInt(a) | @backingInt(b)); }");
        try out.line("pub inline fn has(self: @This(), flag: @This()) bool { return (@backingInt(self) & @backingInt(flag)) == @backingInt(flag); }");
    }
    out.indent -= 1;
    try out.line("};\n");
}

fn emitUnion(out: *Emitter, u: UnionDecl) !void {
    try out.printLine("pub const {s}Type = enum(u8) {{", .{u.name});
    out.indent += 1;
    try out.line("NONE = 0,");
    for (u.variants) |v| {
        try out.writeIndent();
        try out.writeIdent(v.alias);
        try out.print(" = {d},\n", .{v.value});
    }
    try out.line("_,");
    out.indent -= 1;
    try out.line("};\n");

    try out.printLine("pub const {s} = union(enum) {{", .{u.name});
    out.indent += 1;
    for (u.variants) |v| {
        try out.writeIndent();
        try out.writeIdent(v.alias);
        try out.print(": {s},\n", .{v.resolved_zig_type});
    }
    out.indent -= 1;
    try out.line("};\n");
}

fn emitStruct(out: *Emitter, schema: *const Schema, st: StructDecl) !void {
    try out.printLine("pub const {s} = struct {{", .{st.name});
    out.indent += 1;
    try out.line("_buf: []const u8,");
    try out.line("_pos: usize,\n");
    try out.printLine("pub const byte_size: usize = {d};", .{st.byte_size});
    try out.printLine("pub const alignment: usize = {d};\n", .{st.alignment});

    for (st.fields) |f| {
        try out.writeIndent();
        try out.write("pub inline fn ");
        try out.writeIdent(f.name);
        if (f.fixed_len) |n| {
            switch (f.resolved_type) {
                .scalar => |sc| {
                    try out.print("(self: @This()) rt.FixedScalarArray({s}, {d}) {{ return .{{ .buf = self._buf, .pos = self._pos + {d} }}; }}\n", .{
                        sc.zig_type, n, f.struct_offset,
                    });
                },
                .@"enum" => |ei| {
                    const en = schema.enums.items[ei];
                    try out.print("(self: @This()) rt.FixedScalarArray({s}, {d}) {{ return .{{ .buf = self._buf, .pos = self._pos + {d} }}; }}\n", .{
                        en.zig_path, n, f.struct_offset,
                    });
                },
                .@"struct" => |si| {
                    const nested = schema.structs.items[si];
                    try out.print("(self: @This()) rt.FixedStructArray({s}, {d}) {{ return .{{ .buf = self._buf, .pos = self._pos + {d} }}; }}\n", .{
                        nested.zig_path, n, f.struct_offset,
                    });
                },
                else => unreachable,
            }
        } else {
            switch (f.resolved_type) {
                .scalar => |sc| {
                    try out.print("(self: @This()) {s} {{ return rt.readScalar({s}, self._buf, self._pos + {d}); }}\n", .{
                        sc.zig_type, sc.zig_type, f.struct_offset,
                    });
                },
                .@"enum" => |ei| {
                    const en = schema.enums.items[ei];
                    try out.print("(self: @This()) {s} {{ return rt.readScalar({s}, self._buf, self._pos + {d}); }}\n", .{
                        en.zig_path, en.zig_path, f.struct_offset,
                    });
                },
                .@"struct" => |si| {
                    const nested = schema.structs.items[si];
                    try out.print("(self: @This()) {s} {{ return .{{ ._buf = self._buf, ._pos = self._pos + {d} }}; }}\n", .{
                        nested.zig_path, f.struct_offset,
                    });
                },
                else => unreachable,
            }
        }
    }

    try out.write("\n");
    try out.line("pub const Pack = struct {");
    out.indent += 1;
    try out.printLine("pub const byte_size: usize = {d};", .{st.byte_size});
    try out.printLine("pub const alignment: usize = {d};", .{st.alignment});
    for (st.fields) |f| {
        try out.writeIndent();
        try out.writeIdent(f.name);
        if (f.fixed_len) |n| {
            switch (f.resolved_type) {
                .scalar => |sc| {
                    try out.print(": [{d}]{s} = rt.splatArray({d}, {s}, {s}),\n", .{ n, sc.zig_type, n, sc.zig_type, sc.default_lit });
                },
                .@"enum" => |ei| {
                    const en = schema.enums.items[ei];
                    try out.print(": [{d}]{s} = rt.splatArray({d}, {s}, @fromBackingInt(0)),\n", .{ n, en.zig_path, n, en.zig_path });
                },
                .@"struct" => |si| {
                    const nested = schema.structs.items[si];
                    try out.print(": [{d}]{s}.Pack = rt.splatArray({d}, {s}.Pack, .{{}}),\n", .{ n, nested.zig_path, n, nested.zig_path });
                },
                else => unreachable,
            }
        } else {
            switch (f.resolved_type) {
                .scalar => |sc| try out.print(": {s} = {s},\n", .{ sc.zig_type, sc.default_lit }),
                .@"enum" => |ei| try out.print(": {s} = @fromBackingInt(0),\n", .{schema.enums.items[ei].zig_path}),
                .@"struct" => |si| try out.print(": {s}.Pack = .{{}},\n", .{schema.structs.items[si].zig_path}),
                else => unreachable,
            }
        }
    }

    try out.write("\n");
    try out.line("pub fn write(self: @This(), dst: []u8) void {");
    out.indent += 1;
    try out.line("@memset(dst[0..@This().byte_size], 0);");
    if (st.fields.len == 0) try out.line("_ = self;");
    for (st.fields) |f| {
        if (f.fixed_len != null) {
            try out.writeIndent();
            try out.write("for (self.");
            try out.writeIdent(f.name);
            try out.write(", 0..) |_elem, _i| {\n");
            out.indent += 1;
            switch (f.resolved_type) {
                .scalar => |sc| {
                    try out.printLine("rt.writeScalar({s}, dst[{d} + _i * {d}..], _elem);", .{ sc.zig_type, f.struct_offset, sc.size });
                },
                .@"enum" => |ei| {
                    const en = schema.enums.items[ei];
                    try out.printLine("rt.writeScalar({s}, dst[{d} + _i * {d}..], _elem);", .{ en.zig_path, f.struct_offset, en.base_type.size });
                },
                .@"struct" => |si| {
                    const nested = schema.structs.items[si];
                    try out.printLine("_elem.write(dst[{d} + _i * {s}.byte_size..][0..{s}.byte_size]);", .{ f.struct_offset, nested.zig_path, nested.zig_path });
                },
                else => unreachable,
            }
            out.indent -= 1;
            try out.line("}");
        } else {
            switch (f.resolved_type) {
                .scalar => |sc| {
                    try out.writeIndent();
                    try out.print("rt.writeScalar({s}, dst[{d}..], self.", .{ sc.zig_type, f.struct_offset });
                    try out.writeIdent(f.name);
                    try out.write(");\n");
                },
                .@"enum" => |ei| {
                    const en = schema.enums.items[ei];
                    try out.writeIndent();
                    try out.print("rt.writeScalar({s}, dst[{d}..], self.", .{ en.zig_path, f.struct_offset });
                    try out.writeIdent(f.name);
                    try out.write(");\n");
                },
                .@"struct" => |si| {
                    const nested = schema.structs.items[si];
                    try out.writeIndent();
                    try out.write("self.");
                    try out.writeIdent(f.name);
                    try out.print(".write(dst[{d}..][0..{s}.byte_size]);\n", .{ f.struct_offset, nested.zig_path });
                },
                else => unreachable,
            }
        }
    }
    out.indent -= 1;
    try out.line("}");
    out.indent -= 1;
    try out.line("};");
    out.indent -= 1;
    try out.line("};\n");
}

fn hasFieldNamed(fields: []const FieldDecl, target: []const u8) bool {
    for (fields) |f| {
        if (!f.deprecated and std.mem.eql(u8, f.name, target)) return true;
    }
    return false;
}

fn emitTable(out: *Emitter, arena: std.mem.Allocator, schema: *const Schema, tbl_idx: usize) !void {
    const tbl = schema.tables.items[tbl_idx];
    var active_fields: usize = 0;
    for (tbl.fields) |f| {
        if (!f.deprecated) active_fields += 1;
    }

    const from_bytes_name = if (hasFieldNamed(tbl.fields, "fromBytes")) "fromRootBytes" else "fromBytes";
    const from_bytes_verified_name = if (hasFieldNamed(tbl.fields, "fromBytesVerified")) "fromRootBytesVerified" else "fromBytesVerified";
    const verify_fn_name = if (hasFieldNamed(tbl.fields, "verify")) "_verify" else "verify";
    const args_type_name = if (hasFieldNamed(tbl.fields, "Args")) "BuilderArgs" else "Args";
    const create_fn_name = if (hasFieldNamed(tbl.fields, "create")) "createTable" else "create";
    const lookup_fn_name = if (hasFieldNamed(tbl.fields, "lookupByKey")) "findByKey" else "lookupByKey";

    try out.printLine("pub const {s} = struct {{", .{tbl.name});
    out.indent += 1;
    try out.line("_table: rt.Table,\n");

    try out.printLine("pub inline fn {s}(buf: []const u8) @This() {{", .{from_bytes_name});
    out.indent += 1;
    try out.line("return .{ ._table = rt.Table.root(buf) };");
    out.indent -= 1;
    try out.line("}\n");

    try out.printLine("pub fn {s}(buf: []const u8) rt.VerifyError!@This() {{", .{from_bytes_verified_name});
    out.indent += 1;
    try out.line("var v = rt.Verifier.init(buf);");
    const is_root = schema.root_type_table_idx != null and schema.root_type_table_idx.? == tbl_idx;
    if (is_root and schema.file_identifier != null and schema.file_identifier.?.len == 4) {
        try out.line("const root_pos = try v.verifyRoot(_root.file_identifier);");
    } else {
        try out.line("const root_pos = try v.verifyRoot(null);");
    }
    try out.printLine("try {s}(&v, root_pos);", .{verify_fn_name});
    try out.line("return .{ ._table = .{ .buf = buf, .pos = root_pos } };");
    out.indent -= 1;
    try out.line("}\n");

    // Getters & field helpers
    for (tbl.fields) |f| {
        if (f.deprecated) continue;
        if (f.force_align) |fa| {
            try out.printLine("pub const {s}_align: usize = {d};", .{ f.name, fa });
        }
        if (f.is_flexbuffer) {
            try out.printLine("pub const {s}_is_flexbuffer: bool = true;", .{f.name});
        }
        if (f.hash_algo) |algo| {
            if (hashHelperFn(algo)) |h| {
                try out.printLine("pub inline fn {s}Hash(s: []const u8) {s} {{ return rt.{s}(s); }}", .{
                    f.name, h.ret_type, h.fn_name,
                });
            }
        }

        if (!f.is_vector) {
            switch (f.resolved_type) {
                .scalar => |sc| {
                    try out.writeIndent();
                    try out.write("pub inline fn ");
                    try out.writeIdent(f.name);
                    if (f.is_optional_scalar) {
                        try out.print("(self: @This()) ?{s} {{ return self._table.getOptionalScalar({s}, {d}); }}\n", .{
                            sc.zig_type, sc.zig_type, f.slot_id,
                        });
                    } else {
                        const def = try formatScalarDefault(arena, sc, f.default_raw);
                        try out.print("(self: @This()) {s} {{ return self._table.getScalar({s}, {d}, {s}); }}\n", .{
                            sc.zig_type, sc.zig_type, f.slot_id, def,
                        });
                    }
                },
                .@"enum" => |ei| {
                    const en = schema.enums.items[ei];
                    try out.writeIndent();
                    try out.write("pub inline fn ");
                    try out.writeIdent(f.name);
                    if (f.is_optional_scalar) {
                        try out.print("(self: @This()) ?{s} {{ return self._table.getOptionalScalar({s}, {d}); }}\n", .{
                            en.zig_path, en.zig_path, f.slot_id,
                        });
                    } else {
                        const def = try formatEnumDefault(arena, en, f);
                        try out.print("(self: @This()) {s} {{ return self._table.getScalar({s}, {d}, {s}); }}\n", .{
                            en.zig_path, en.zig_path, f.slot_id, def,
                        });
                    }
                },
                .string => {
                    try out.writeIndent();
                    try out.write("pub inline fn ");
                    try out.writeIdent(f.name);
                    try out.print("(self: @This()) ?[]const u8 {{ return self._table.getString({d}); }}\n", .{f.slot_id});
                },
                .@"struct" => |si| {
                    const st = schema.structs.items[si];
                    try out.writeIndent();
                    try out.write("pub inline fn ");
                    try out.writeIdent(f.name);
                    try out.print("(self: @This()) ?{s} {{ return self._table.getStruct({s}, {d}); }}\n", .{
                        st.zig_path, st.zig_path, f.slot_id,
                    });
                },
                .table => |ti| {
                    const sub = schema.tables.items[ti];
                    try out.writeIndent();
                    try out.write("pub inline fn ");
                    try out.writeIdent(f.name);
                    try out.print("(self: @This()) ?{s} {{ const t = self._table.getTable({d}) orelse return null; return .{{ ._table = t }}; }}\n", .{
                        sub.zig_path, f.slot_id,
                    });
                },
                .@"union" => |ui| {
                    const u = schema.unions.items[ui];
                    try out.printLine("pub inline fn {s}_type(self: @This()) {s}Type {{ return self._table.getScalar({s}Type, {d}, .NONE); }}", .{
                        f.name, u.zig_path, u.zig_path, f.slot_id,
                    });
                    try out.writeIndent();
                    try out.write("pub inline fn ");
                    try out.writeIdent(f.name);
                    try out.print("(self: @This()) ?{s} {{\n", .{u.zig_path});
                    out.indent += 1;
                    try out.printLine("const tag = self.{s}_type();", .{f.name});
                    try out.line("if (tag == .NONE) return null;");
                    try out.printLine("const target = self._table.getOffsetTarget({d}) orelse return null;", .{f.slot_id + 1});
                    try out.line("return switch (tag) {");
                    out.indent += 1;
                    for (u.variants) |v| {
                        try out.writeIndent();
                        try out.write(".");
                        try out.writeIdent(v.alias);
                        try out.write(" => .{ .");
                        try out.writeIdent(v.alias);
                        switch (v.resolved_kind) {
                            .table => try out.write(" = .{ ._table = .{ .buf = self._table.buf, .pos = target } } },\n"),
                            .@"struct" => try out.write(" = .{ ._buf = self._table.buf, ._pos = target } },\n"),
                            .string => try out.write(" = rt.readStringAt(self._table.buf, target) },\n"),
                        }
                    }
                    try out.line("else => null,");
                    out.indent -= 1;
                    try out.line("};");
                    out.indent -= 1;
                    try out.line("}");
                },
                .unresolved => return error.UnknownFieldType,
            }
        } else {
            switch (f.resolved_type) {
                .@"union" => |ui| {
                    const u = schema.unions.items[ui];
                    try out.printLine("pub inline fn {s}_type(self: @This()) ?rt.ScalarVector({s}Type) {{ return self._table.getScalarVector({s}Type, {d}); }}", .{
                        f.name, u.zig_path, u.zig_path, f.slot_id,
                    });
                    try out.writeIndent();
                    try out.write("pub inline fn ");
                    try out.writeIdent(f.name);
                    try out.print("(self: @This()) ?rt.UnionVector({s}, {s}Type) {{ return self._table.getUnionVector({s}, {s}Type, {d}); }}\n", .{
                        u.zig_path, u.zig_path, u.zig_path, u.zig_path, f.slot_id,
                    });
                },
                .scalar => |sc| {
                    try out.writeIndent();
                    try out.write("pub inline fn ");
                    try out.writeIdent(f.name);
                    if (std.mem.eql(u8, sc.zig_type, "u8")) {
                        try out.print("(self: @This()) ?[]const u8 {{ return self._table.getBytes({d}); }}\n", .{f.slot_id});
                    } else {
                        try out.print("(self: @This()) ?rt.ScalarVector({s}) {{ return self._table.getScalarVector({s}, {d}); }}\n", .{
                            sc.zig_type, sc.zig_type, f.slot_id,
                        });
                    }
                },
                .@"enum" => |ei| {
                    const en = schema.enums.items[ei];
                    try out.writeIndent();
                    try out.write("pub inline fn ");
                    try out.writeIdent(f.name);
                    try out.print("(self: @This()) ?rt.ScalarVector({s}) {{ return self._table.getScalarVector({s}, {d}); }}\n", .{
                        en.zig_path, en.zig_path, f.slot_id,
                    });
                },
                .string => {
                    try out.writeIndent();
                    try out.write("pub inline fn ");
                    try out.writeIdent(f.name);
                    try out.print("(self: @This()) ?rt.StringVector {{ return self._table.getStringVector({d}); }}\n", .{f.slot_id});
                },
                .@"struct" => |si| {
                    const st = schema.structs.items[si];
                    try out.writeIndent();
                    try out.write("pub inline fn ");
                    try out.writeIdent(f.name);
                    try out.print("(self: @This()) ?rt.StructVector({s}) {{ return self._table.getStructVector({s}, {d}); }}\n", .{
                        st.zig_path, st.zig_path, f.slot_id,
                    });
                },
                .table => |ti| {
                    const sub = schema.tables.items[ti];
                    try out.writeIndent();
                    try out.write("pub inline fn ");
                    try out.writeIdent(f.name);
                    try out.print("(self: @This()) ?rt.TableVector({s}) {{ return self._table.getTableVector({s}, {d}); }}\n", .{
                        sub.zig_path, sub.zig_path, f.slot_id,
                    });
                },
                .unresolved => return error.UnknownFieldType,
            }

            if (f.nested_table_idx) |nti| {
                const nt = schema.tables.items[nti];
                try out.printLine("pub inline fn {s}Nested(self: @This()) ?{s} {{ const bytes = self.{s}() orelse return null; return {s}.fromBytes(bytes); }}", .{
                    f.name, nt.zig_path, f.name, nt.zig_path,
                });
                try out.printLine("pub fn {s}NestedVerified(self: @This()) rt.VerifyError!?{s} {{ const bytes = self.{s}() orelse return null; return try {s}.fromBytesVerified(bytes); }}", .{
                    f.name, nt.zig_path, f.name, nt.zig_path,
                });
            }
        }
    }

    // Binary-search lookupByKey for (key) fields
    for (tbl.fields) |f| {
        if (f.deprecated or !f.is_key or f.is_vector or f.is_optional_scalar) continue;
        switch (f.resolved_type) {
            .string => {
                try out.write("\n");
                try out.printLine("pub fn {s}(vec: rt.TableVector(@This()), key: []const u8) ?@This() {{", .{lookup_fn_name});
                out.indent += 1;
                try out.line("var lo: usize = 0;");
                try out.line("var hi: usize = vec.len;");
                try out.line("while (lo < hi) {");
                out.indent += 1;
                try out.line("const mid = lo + (hi - lo) / 2;");
                try out.line("const item = vec.at(mid);");
                try out.writeIndent();
                try out.write("const cur = item.");
                try out.writeIdent(f.name);
                try out.write("() orelse \"\";\n");
                try out.line("switch (std.mem.order(u8, cur, key)) {");
                out.indent += 1;
                try out.line(".lt => lo = mid + 1,");
                try out.line(".gt => hi = mid,");
                try out.line(".eq => return item,");
                out.indent -= 1;
                try out.line("}");
                out.indent -= 1;
                try out.line("}");
                try out.line("return null;");
                out.indent -= 1;
                try out.line("}");
                break;
            },
            .scalar => |sc| {
                try out.write("\n");
                try out.printLine("pub fn {s}(vec: rt.TableVector(@This()), key: {s}) ?@This() {{", .{ lookup_fn_name, sc.zig_type });
                out.indent += 1;
                try out.line("var lo: usize = 0;");
                try out.line("var hi: usize = vec.len;");
                try out.line("while (lo < hi) {");
                out.indent += 1;
                try out.line("const mid = lo + (hi - lo) / 2;");
                try out.line("const item = vec.at(mid);");
                try out.writeIndent();
                try out.print("switch (rt.orderScalar({s}, item.", .{sc.zig_type});
                try out.writeIdent(f.name);
                try out.write("(), key)) {\n");
                out.indent += 1;
                try out.line(".lt => lo = mid + 1,");
                try out.line(".gt => hi = mid,");
                try out.line(".eq => return item,");
                out.indent -= 1;
                try out.line("}");
                out.indent -= 1;
                try out.line("}");
                try out.line("return null;");
                out.indent -= 1;
                try out.line("}");
                break;
            },
            .@"enum" => |ei| {
                const en = schema.enums.items[ei];
                try out.write("\n");
                try out.printLine("pub fn {s}(vec: rt.TableVector(@This()), key: {s}) ?@This() {{", .{ lookup_fn_name, en.zig_path });
                out.indent += 1;
                try out.line("var lo: usize = 0;");
                try out.line("var hi: usize = vec.len;");
                try out.line("while (lo < hi) {");
                out.indent += 1;
                try out.line("const mid = lo + (hi - lo) / 2;");
                try out.line("const item = vec.at(mid);");
                try out.writeIndent();
                try out.print("switch (rt.orderScalar({s}, item.", .{en.zig_path});
                try out.writeIdent(f.name);
                try out.write("(), key)) {\n");
                out.indent += 1;
                try out.line(".lt => lo = mid + 1,");
                try out.line(".gt => hi = mid,");
                try out.line(".eq => return item,");
                out.indent -= 1;
                try out.line("}");
                out.indent -= 1;
                try out.line("}");
                try out.line("return null;");
                out.indent -= 1;
                try out.line("}");
                break;
            },
            else => {},
        }
    }

    // Verifier
    try out.write("\n");
    try out.printLine("pub fn {s}(v: *rt.Verifier, _pos: usize) rt.VerifyError!void {{", .{verify_fn_name});
    out.indent += 1;
    try out.line("const vt = try v.verifyTableHeader(_pos);");
    if (active_fields == 0) try out.line("_ = vt;");
    for (tbl.fields) |f| {
        if (f.deprecated) continue;
        const req = if (f.required) "true" else "false";
        if (!f.is_vector) {
            switch (f.resolved_type) {
                .scalar => |sc| try out.printLine("try v.verifyScalar(vt, {d}, {s}, {s});", .{ f.slot_id, sc.zig_type, req }),
                .@"enum" => |ei| try out.printLine("try v.verifyScalar(vt, {d}, {s}, {s});", .{ f.slot_id, schema.enums.items[ei].base_type.zig_type, req }),
                .string => try out.printLine("try v.verifyString(vt, {d}, {s});", .{ f.slot_id, req }),
                .@"struct" => |si| {
                    const st = schema.structs.items[si];
                    const al = @max(st.alignment, f.force_align orelse 1);
                    try out.printLine("try v.verifyStruct(vt, {d}, {s}.byte_size, {d}, {s});", .{ f.slot_id, st.zig_path, al, req });
                },
                .table => |ti| try out.printLine("try v.verifyTable(vt, {d}, {s}, {s});", .{ f.slot_id, schema.tables.items[ti].zig_path, req }),
                .@"union" => |ui| {
                    const u = schema.unions.items[ui];
                    try out.printLine("try v.verifyScalar(vt, {d}, u8, {s});", .{ f.slot_id, req });
                    try out.printLine("if (try v.fieldPos(vt, {d}, 1, 1)) |tag_pos| {{", .{f.slot_id});
                    out.indent += 1;
                    try out.printLine("const tag: {s}Type = @fromBackingInt(v.buf[tag_pos]);", .{u.zig_path});
                    try out.line("switch (tag) {");
                    out.indent += 1;
                    if (f.required) try out.line(".NONE => return error.MissingRequiredField,");
                    for (u.variants) |v| {
                        try out.writeIndent();
                        try out.write(".");
                        try out.writeIdent(v.alias);
                        switch (v.resolved_kind) {
                            .table => try out.print(" => try v.verifyTable(vt, {d}, {s}, true),\n", .{ f.slot_id + 1, v.resolved_zig_type }),
                            .@"struct" => try out.print(" => try v.verifyUnionStruct(vt, {d}, {s}.byte_size, {s}.alignment, true),\n", .{
                                f.slot_id + 1, v.resolved_zig_type, v.resolved_zig_type,
                            }),
                            .string => try out.print(" => try v.verifyString(vt, {d}, true),\n", .{f.slot_id + 1}),
                        }
                    }
                    try out.line("else => {},");
                    out.indent -= 1;
                    try out.line("}");
                    out.indent -= 1;
                    try out.line("}");
                },
                .unresolved => return error.UnknownFieldType,
            }
        } else {
            const fa = f.force_align orelse 1;
            switch (f.resolved_type) {
                .scalar => |sc| try out.printLine("try v.verifyScalarVector(vt, {d}, {d}, {d}, {s});", .{ f.slot_id, sc.size, @max(sc.align_bytes, fa), req }),
                .@"enum" => |ei| {
                    const bt = schema.enums.items[ei].base_type;
                    try out.printLine("try v.verifyScalarVector(vt, {d}, {d}, {d}, {s});", .{ f.slot_id, bt.size, @max(bt.align_bytes, fa), req });
                },
                .string => try out.printLine("try v.verifyStringVector(vt, {d}, {s});", .{ f.slot_id, req }),
                .@"struct" => |si| {
                    const st = schema.structs.items[si];
                    try out.printLine("try v.verifyScalarVector(vt, {d}, {s}.byte_size, {d}, {s});", .{ f.slot_id, st.zig_path, @max(st.alignment, fa), req });
                },
                .table => |ti| try out.printLine("try v.verifyTableVector(vt, {d}, {s}, {s});", .{ f.slot_id, schema.tables.items[ti].zig_path, req }),
                .@"union" => |ui| {
                    const u = schema.unions.items[ui];
                    try out.printLine("try v.verifyUnionVector(vt, {d}, {s}, {s}Type, {s});", .{ f.slot_id, u.zig_path, u.zig_path, req });
                },
                .unresolved => return error.UnknownFieldType,
            }
        }
    }
    out.indent -= 1;
    try out.line("}\n");

    // Builder Args
    try out.printLine("pub const {s} = struct {{", .{args_type_name});
    out.indent += 1;
    for (tbl.fields) |f| {
        if (f.deprecated) continue;
        if (!f.is_vector) {
            switch (f.resolved_type) {
                .scalar => |sc| {
                    try out.writeIndent();
                    try out.writeIdent(f.name);
                    if (f.is_optional_scalar) {
                        try out.print(": ?{s} = null,\n", .{sc.zig_type});
                    } else {
                        const def = try formatScalarDefault(arena, sc, f.default_raw);
                        try out.print(": {s} = {s},\n", .{ sc.zig_type, def });
                    }
                },
                .@"enum" => |ei| {
                    const en = schema.enums.items[ei];
                    try out.writeIndent();
                    try out.writeIdent(f.name);
                    if (f.is_optional_scalar) {
                        try out.print(": ?{s} = null,\n", .{en.zig_path});
                    } else {
                        const def = try formatEnumDefault(arena, en, f);
                        try out.print(": {s} = {s},\n", .{ en.zig_path, def });
                    }
                },
                .@"struct" => |si| {
                    try out.writeIndent();
                    try out.writeIdent(f.name);
                    try out.print(": ?{s}.Pack = null,\n", .{schema.structs.items[si].zig_path});
                },
                .@"union" => |ui| {
                    const u = schema.unions.items[ui];
                    try out.printLine("{s}_type: {s}Type = .NONE,", .{ f.name, u.zig_path });
                    try out.writeIndent();
                    try out.writeIdent(f.name);
                    try out.write(": rt.Offset = 0,\n");
                },
                else => {
                    try out.writeIndent();
                    try out.writeIdent(f.name);
                    try out.write(": rt.Offset = 0,\n");
                },
            }
        } else if (f.resolved_type == .@"union") {
            try out.printLine("{s}_type: rt.Offset = 0,", .{f.name});
            try out.writeIndent();
            try out.writeIdent(f.name);
            try out.write(": rt.Offset = 0,\n");
        } else {
            try out.writeIndent();
            try out.writeIdent(f.name);
            try out.write(": rt.Offset = 0,\n");
        }
    }
    out.indent -= 1;
    try out.line("};\n");

    // Builder create()
    try out.printLine("pub fn {s}(b: *rt.Builder, args: {s}) !rt.Offset {{", .{ create_fn_name, args_type_name });
    out.indent += 1;
    if (active_fields == 0) try out.line("_ = args;");
    try out.printLine("try b.startTable({d});", .{tbl.total_slots});
    for (tbl.fields) |f| {
        if (f.deprecated) continue;
        if (!f.is_vector) {
            switch (f.resolved_type) {
                .scalar => |sc| {
                    try out.writeIndent();
                    if (f.is_optional_scalar) {
                        try out.print("try b.addOptionalScalar({s}, {d}, args.", .{ sc.zig_type, f.slot_id });
                        try out.writeIdent(f.name);
                        try out.write(");\n");
                    } else {
                        const def = try formatScalarDefault(arena, sc, f.default_raw);
                        try out.print("try b.addScalar({s}, {d}, args.", .{ sc.zig_type, f.slot_id });
                        try out.writeIdent(f.name);
                        try out.print(", {s});\n", .{def});
                    }
                },
                .@"enum" => |ei| {
                    const en = schema.enums.items[ei];
                    try out.writeIndent();
                    if (f.is_optional_scalar) {
                        try out.print("try b.addOptionalScalar({s}, {d}, args.", .{ en.zig_path, f.slot_id });
                        try out.writeIdent(f.name);
                        try out.write(");\n");
                    } else {
                        const def = try formatEnumDefault(arena, en, f);
                        try out.print("try b.addScalar({s}, {d}, args.", .{ en.zig_path, f.slot_id });
                        try out.writeIdent(f.name);
                        try out.print(", {s});\n", .{def});
                    }
                },
                .@"struct" => |si| {
                    const st = schema.structs.items[si];
                    const al = @max(st.alignment, f.force_align orelse 1);
                    try out.writeIndent();
                    try out.write("if (args.");
                    try out.writeIdent(f.name);
                    try out.print(") |s| {{ var raw: [{s}.byte_size]u8 = undefined; s.write(&raw); try b.addStructBytes({d}, &raw, {d}); }}\n", .{
                        st.zig_path, f.slot_id, al,
                    });
                },
                .@"union" => |ui| {
                    const u = schema.unions.items[ui];
                    try out.printLine("try b.addScalar({s}Type, {d}, args.{s}_type, .NONE);", .{ u.zig_path, f.slot_id, f.name });
                    try out.writeIndent();
                    try out.print("try b.addOffset({d}, args.", .{f.slot_id + 1});
                    try out.writeIdent(f.name);
                    try out.write(");\n");
                },
                else => {
                    try out.writeIndent();
                    try out.print("try b.addOffset({d}, args.", .{f.slot_id});
                    try out.writeIdent(f.name);
                    try out.write(");\n");
                },
            }
        } else if (f.resolved_type == .@"union") {
            try out.printLine("try b.addOffset({d}, args.{s}_type);", .{ f.slot_id, f.name });
            try out.writeIndent();
            try out.print("try b.addOffset({d}, args.", .{f.slot_id + 1});
            try out.writeIdent(f.name);
            try out.write(");\n");
        } else {
            try out.writeIndent();
            try out.print("try b.addOffset({d}, args.", .{f.slot_id});
            try out.writeIdent(f.name);
            try out.write(");\n");
        }
    }
    try out.line("return b.endTable();");
    out.indent -= 1;
    try out.line("}");
    out.indent -= 1;
    try out.line("};\n");
}

fn emitRpcService(out: *Emitter, svc: RpcServiceDecl) !void {
    try out.printLine("pub const {s} = struct {{", .{svc.name});
    out.indent += 1;
    try out.writeIndent();
    try out.write("pub const service_name: []const u8 = ");
    try out.writeZigString(svc.fqn);
    try out.write(";\n");

    try out.line("pub const Method = enum {");
    out.indent += 1;
    for (svc.methods) |m| {
        try out.writeIndent();
        try out.writeIdent(m.name);
        try out.write(",\n");
    }
    out.indent -= 1;
    try out.line("};\n");

    for (svc.methods) |m| {
        try out.writeIndent();
        try out.write("pub const ");
        try out.writeIdent(m.name);
        try out.write(" = struct {\n");
        out.indent += 1;
        try out.writeIndent();
        try out.write("pub const name: []const u8 = ");
        try out.writeZigString(m.name);
        try out.write(";\n");
        try out.printLine("pub const Request = {s};", .{m.req_zig_path});
        try out.printLine("pub const Response = {s};", .{m.resp_zig_path});
        try out.printLine("pub const streaming: rt.RpcStreaming = {s};", .{rpcStreamingVariant(m.streaming)});
        try out.printLine("pub const idempotent: bool = {s};", .{if (m.idempotent) "true" else "false"});
        out.indent -= 1;
        try out.line("};");
    }

    out.indent -= 1;
    try out.line("};\n");
}

fn emitNsNode(out: *Emitter, arena: std.mem.Allocator, schema: *const Schema, node: *const NsNode) !void {
    for (node.enum_indices.items) |ei| try emitEnum(out, schema.enums.items[ei]);
    for (node.union_indices.items) |ui| try emitUnion(out, schema.unions.items[ui]);
    for (node.struct_indices.items) |si| try emitStruct(out, schema, schema.structs.items[si]);
    for (node.table_indices.items) |ti| try emitTable(out, arena, schema, ti);
    for (node.rpc_indices.items) |ri| try emitRpcService(out, schema.rpc_services.items[ri]);

    for (node.children.items) |ch| {
        try out.writeIndent();
        try out.write("pub const ");
        try out.writeIdent(ch.name);
        try out.write(" = struct {\n");
        out.indent += 1;
        try emitNsNode(out, arena, schema, ch);
        out.indent -= 1;
        try out.line("};\n");
    }
}

fn isReservedTopLevel(name: []const u8) bool {
    const reserved = [_][]const u8{ "std", "rt", "_root", "Root", "file_identifier" };
    for (reserved) |r| if (std.mem.eql(u8, name, r)) return true;
    return false;
}

fn countShortName(schema: *const Schema, root_ns: *const NsNode, target: []const u8) usize {
    var count: usize = 0;
    if (isReservedTopLevel(target)) return 2;
    for (root_ns.children.items) |ch| {
        if (std.mem.eql(u8, ch.name, target)) count += 1;
    }
    for (schema.enums.items) |e| if (std.mem.eql(u8, e.name, target)) {
        count += 1;
    };
    for (schema.structs.items) |s| if (std.mem.eql(u8, s.name, target)) {
        count += 1;
    };
    for (schema.tables.items) |t| if (std.mem.eql(u8, t.name, target)) {
        count += 1;
    };
    for (schema.rpc_services.items) |r| if (std.mem.eql(u8, r.name, target)) {
        count += 1;
    };
    for (schema.unions.items) |u| {
        if (std.mem.eql(u8, u.name, target)) count += 1;
        if (target.len == u.name.len + 4 and std.mem.startsWith(u8, target, u.name) and std.mem.endsWith(u8, target, "Type")) {
            count += 1;
        }
    }
    return count;
}

fn emitZig(gpa: std.mem.Allocator, arena: std.mem.Allocator, schema: *const Schema) ![]u8 {
    var out: Emitter = .{ .gpa = gpa };
    errdefer out.deinit();

    try out.line("// Generated by fbs_gen. Do not edit.");
    try out.line("const std = @import(\"std\");");
    try out.line("pub const rt = @import(\"fbs_rt\");");
    try out.line("const _root = @This();\n");

    if (schema.namespace) |ns| try out.printLine("// namespace {s}", .{ns});
    if (schema.file_identifier) |fid| {
        if (fid.len != 4) return error.InvalidFileIdentifierLength;
        try out.write("pub const file_identifier: *const [4]u8 = ");
        try out.writeZigString(fid);
        try out.write(";\n");
    }
    if (schema.root_type_table_idx) |ti| {
        try out.printLine("pub const Root = {s};", .{schema.tables.items[ti].zig_path});
    }
    try out.write("\n");

    var root_ns: NsNode = .{ .name = "" };
    for (schema.enums.items, 0..) |e, i| {
        const node = try root_ns.getOrCreatePath(arena, e.namespace);
        try node.enum_indices.append(arena, i);
    }
    for (schema.unions.items, 0..) |u, i| {
        const node = try root_ns.getOrCreatePath(arena, u.namespace);
        try node.union_indices.append(arena, i);
    }
    for (schema.structs.items, 0..) |s, i| {
        const node = try root_ns.getOrCreatePath(arena, s.namespace);
        try node.struct_indices.append(arena, i);
    }
    for (schema.tables.items, 0..) |t, i| {
        const node = try root_ns.getOrCreatePath(arena, t.namespace);
        try node.table_indices.append(arena, i);
    }
    for (schema.rpc_services.items, 0..) |r, i| {
        const node = try root_ns.getOrCreatePath(arena, r.namespace);
        try node.rpc_indices.append(arena, i);
    }

    try emitNsNode(&out, arena, schema, &root_ns);

    // Re-export unique short names from nested namespaces at top level for ergonomics.
    var emitted_alias_header = false;
    const emitAlias = struct {
        fn run(e: *Emitter, hdr: *bool, short: []const u8, zig_path: []const u8) !void {
            if (!hdr.*) {
                try e.line("// Convenience aliases for unique namespaced types.");
                hdr.* = true;
            }
            try e.write("pub const ");
            try e.writeIdent(short);
            try e.print(" = {s};\n", .{zig_path});
        }
    }.run;

    for (schema.enums.items) |e| {
        if (e.namespace.len > 0 and countShortName(schema, &root_ns, e.name) == 1) {
            try emitAlias(&out, &emitted_alias_header, e.name, e.zig_path);
        }
    }
    for (schema.unions.items) |u| {
        if (u.namespace.len > 0) {
            const type_short = try arena.print("{s}Type", .{u.name});
            if (countShortName(schema, &root_ns, type_short) == 1) {
                const type_path = try arena.print("{s}Type", .{u.zig_path});
                try emitAlias(&out, &emitted_alias_header, type_short, type_path);
            }
            if (countShortName(schema, &root_ns, u.name) == 1) {
                try emitAlias(&out, &emitted_alias_header, u.name, u.zig_path);
            }
        }
    }
    for (schema.structs.items) |s| {
        if (s.namespace.len > 0 and countShortName(schema, &root_ns, s.name) == 1) {
            try emitAlias(&out, &emitted_alias_header, s.name, s.zig_path);
        }
    }
    for (schema.tables.items) |t| {
        if (t.namespace.len > 0 and countShortName(schema, &root_ns, t.name) == 1) {
            try emitAlias(&out, &emitted_alias_header, t.name, t.zig_path);
        }
    }
    for (schema.rpc_services.items) |r| {
        if (r.namespace.len > 0 and countShortName(schema, &root_ns, r.name) == 1) {
            try emitAlias(&out, &emitted_alias_header, r.name, r.zig_path);
        }
    }

    return out.buf.toOwnedSlice(gpa);
}

// --- Include Path Helpers & Loaders ---

fn dirName(path: []const u8) []const u8 {
    var i = path.len;
    while (i > 0) {
        i -= 1;
        if (path[i] == '/' or path[i] == '\\') return path[0..i];
    }
    return "";
}

fn isAbsolutePath(path: []const u8) bool {
    if (path.len == 0) return false;
    if (path[0] == '/' or path[0] == '\\') return true;
    if (path.len >= 2 and std.ascii.isAlphabetic(path[0]) and path[1] == ':') return true;
    return false;
}

fn joinPath(arena: std.mem.Allocator, base: []const u8, rel: []const u8) ![]const u8 {
    if (base.len == 0 or isAbsolutePath(rel)) return rel;
    if (base[base.len - 1] == '/' or base[base.len - 1] == '\\') {
        return arena.print("{s}{s}", .{ base, rel });
    }
    return arena.print("{s}/{s}", .{ base, rel });
}

fn normalizePath(arena: std.mem.Allocator, raw: []const u8) ![]const u8 {
    var segs: std.ArrayList([]const u8) = .empty;
    var prefix: []const u8 = "";
    var rest = raw;

    if (rest.len >= 2 and std.ascii.isAlphabetic(rest[0]) and rest[1] == ':') {
        prefix = rest[0..2];
        rest = rest[2..];
    }
    const leading_slash = rest.len > 0 and (rest[0] == '/' or rest[0] == '\\');

    var it = std.mem.tokenizeAny(u8, rest, "/\\");
    while (it.next()) |seg| {
        if (std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) {
            if (segs.items.len > 0 and !std.mem.eql(u8, segs.items[segs.items.len - 1], "..")) {
                _ = segs.pop();
            } else if (!leading_slash) {
                try segs.append(arena, "..");
            }
        } else {
            try segs.append(arena, seg);
        }
    }

    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, prefix);
    if (leading_slash) try out.append(arena, '/');
    for (segs.items, 0..) |seg, i| {
        if (i > 0) try out.append(arena, '/');
        try out.appendSlice(arena, seg);
    }
    if (out.items.len == 0) try out.append(arena, '.');
    return out.toOwnedSlice(arena);
}

pub const VirtualFile = struct {
    path: []const u8,
    src: []const u8,
};

const ResolvedInclude = struct {
    norm_path: []const u8,
    dir: []const u8,
    src: []const u8,
};

const Loader = union(enum) {
    none,
    virtual: []const VirtualFile,
    fs: struct {
        io: std.Io,
        include_dirs: []const []const u8,
    },

    fn load(self: Loader, arena: std.mem.Allocator, cur_dir: []const u8, inc_path: []const u8) !ResolvedInclude {
        switch (self) {
            .none => return error.IncludeNotFound,
            .virtual => |files| {
                const candidate = try normalizePath(arena, try joinPath(arena, cur_dir, inc_path));
                for (files) |vf| {
                    const vf_norm = try normalizePath(arena, vf.path);
                    if (std.mem.eql(u8, vf_norm, candidate)) {
                        return .{ .norm_path = vf_norm, .dir = dirName(vf_norm), .src = vf.src };
                    }
                }
                const direct = try normalizePath(arena, inc_path);
                for (files) |vf| {
                    const vf_norm = try normalizePath(arena, vf.path);
                    if (std.mem.eql(u8, vf_norm, direct)) {
                        return .{ .norm_path = vf_norm, .dir = dirName(vf_norm), .src = vf.src };
                    }
                }
                return error.IncludeNotFound;
            },
            .fs => |fs_ctx| {
                const rel_candidate = try normalizePath(arena, try joinPath(arena, cur_dir, inc_path));
                if (std.Io.Dir.cwd().readFileAlloc(fs_ctx.io, rel_candidate, arena, .limited(64 * 1024 * 1024))) |data| {
                    return .{ .norm_path = rel_candidate, .dir = dirName(rel_candidate), .src = data };
                } else |err| switch (err) {
                    error.FileNotFound => {},
                    else => return err,
                }
                for (fs_ctx.include_dirs) |idir| {
                    const cand = try normalizePath(arena, try joinPath(arena, idir, inc_path));
                    if (std.Io.Dir.cwd().readFileAlloc(fs_ctx.io, cand, arena, .limited(64 * 1024 * 1024))) |data| {
                        return .{ .norm_path = cand, .dir = dirName(cand), .src = data };
                    } else |err| switch (err) {
                        error.FileNotFound => {},
                        else => return err,
                    }
                }
                return error.IncludeNotFound;
            },
        }
    }
};

fn parseRecursive(
    arena: std.mem.Allocator,
    schema: *Schema,
    visited: *std.ArrayList([]const u8),
    loader: Loader,
    norm_path: []const u8,
    cur_dir: []const u8,
    src: []const u8,
    is_main: bool,
) !void {
    for (visited.items) |v| {
        if (std.mem.eql(u8, v, norm_path)) return;
    }
    try visited.append(arena, norm_path);

    var lex: Lexer = .{ .arena = arena, .src = src };
    var tokens: std.ArrayList(Token) = .empty;
    while (true) {
        const tok = try lex.next();
        try tokens.append(arena, tok);
        if (tok.kind == .eof) break;
    }

    var includes: std.ArrayList([]const u8) = .empty;
    var parser: Parser = .{ .arena = arena, .tokens = tokens.items };
    try parser.parseFileInto(schema, &includes, is_main);

    for (includes.items) |inc_path| {
        const resolved = try loader.load(arena, cur_dir, inc_path);
        try parseRecursive(arena, schema, visited, loader, resolved.norm_path, resolved.dir, resolved.src, false);
    }
}

pub fn compileSchema(gpa: std.mem.Allocator, src: []const u8) ![]u8 {
    return compileSchemaWithIncludes(gpa, src, &.{});
}

pub fn compileSchemaWithIncludes(gpa: std.mem.Allocator, src: []const u8, virtual_files: []const VirtualFile) ![]u8 {
    var arena_impl: std.heap.ArenaAllocator = .init(gpa);
    defer arena_impl.deinit();
    const arena = arena_impl.allocator();

    var schema: Schema = .{};
    var visited: std.ArrayList([]const u8) = .empty;
    const loader: Loader = if (virtual_files.len == 0) .none else .{ .virtual = virtual_files };
    try parseRecursive(arena, &schema, &visited, loader, "<root>", "", src, true);
    try resolveSchema(&schema, arena);
    return emitZig(gpa, arena, &schema);
}

pub fn compileSchemaFile(
    gpa: std.mem.Allocator,
    io: std.Io,
    input_path: []const u8,
    include_dirs: []const []const u8,
) ![]u8 {
    var arena_impl: std.heap.ArenaAllocator = .init(gpa);
    defer arena_impl.deinit();
    const arena = arena_impl.allocator();

    const norm = try normalizePath(arena, input_path);
    const src = try std.Io.Dir.cwd().readFileAlloc(io, norm, arena, .limited(64 * 1024 * 1024));

    var schema: Schema = .{};
    var visited: std.ArrayList([]const u8) = .empty;
    const loader: Loader = .{ .fs = .{ .io = io, .include_dirs = include_dirs } };
    try parseRecursive(arena, &schema, &visited, loader, norm, dirName(norm), src, true);
    try resolveSchema(&schema, arena);
    return emitZig(gpa, arena, &schema);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);

    var in_path: ?[]const u8 = null;
    var out_path: ?[]const u8 = null;
    var include_dirs: std.ArrayList([]const u8) = .empty;

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if ((std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "--out")) and i + 1 < args.len) {
            i += 1;
            out_path = args[i];
        } else if ((std.mem.eql(u8, arg, "-I") or std.mem.eql(u8, arg, "--include")) and i + 1 < args.len) {
            i += 1;
            try include_dirs.append(arena, args[i]);
        } else if (std.mem.startsWith(u8, arg, "-I") and arg.len > 2) {
            try include_dirs.append(arena, arg[2..]);
        } else if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            try std.Io.File.stdout().writeStreamingAll(
                io,
                "Usage: fbs_gen <schema.fbs> [-I <include_dir> ...] [-o <out.zig>]\n",
            );
            return;
        } else {
            in_path = arg;
        }
    }

    const input = in_path orelse {
        std.debug.print("Usage: fbs_gen <schema.fbs> [-I <include_dir> ...] [-o <out.zig>]\n", .{});
        return error.MissingInput;
    };

    const zig_code = try compileSchemaFile(gpa, io, input, include_dirs.items);
    defer gpa.free(zig_code);

    if (out_path) |path| {
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = zig_code });
    } else {
        try std.Io.File.stdout().writeStreamingAll(io, zig_code);
    }
}

test "codegen parses monster schema with structs, enums, unions, and vectors" {
    const schema =
        \\namespace MyGame.Sample;
        \\file_identifier "MONS";
        \\
        \\enum Color : byte { Red = 0, Green, Blue = 2 }
        \\
        \\struct Vec3 {
        \\  x: float;
        \\  y: float;
        \\  z: float;
        \\}
        \\
        \\table Weapon {
        \\  name: string;
        \\  damage: short;
        \\}
        \\
        \\union Equipment { Weapon }
        \\
        \\table Monster {
        \\  pos: Vec3;
        \\  mana: short = 150;
        \\  hp: short = 100;
        \\  name: string (required);
        \\  inventory: [ubyte];
        \\  color: Color = Blue;
        \\  weapons: [Weapon];
        \\  equipped: Equipment;
        \\}
        \\
        \\root_type Monster;
    ;

    const code = try compileSchema(std.testing.allocator, schema);
    defer std.testing.allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "pub const file_identifier: *const [4]u8 = \"MONS\";") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const byte_size: usize = 12;") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const EquipmentType = enum(u8)") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub inline fn equipped(self: @This()) ?_root.MyGame.Sample.Equipment") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "try v.verifyString(vt, 3, true);") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const Monster = _root.MyGame.Sample.Monster;") != null);
}

test "includes, scoped namespaces, optional scalars, fixed arrays, non-table unions, rpc, attributes, and literals" {
    const common_fbs =
        \\namespace Common;
        \\struct Node (force_align: 16) {
        \\  coords: [float:3];
        \\  tag: ubyte;
        \\}
        \\enum Perm : ubyte (bit_flags) {
        \\  Read = 0,
        \\  Write,
        \\  Exec = 3,
        \\}
    ;

    const main_fbs =
        \\include "sub/common.fbs";
        \\namespace App;
        \\file_identifier "A\"BC";
        \\
        \\struct Node {
        \\  id: uint;
        \\}
        \\
        \\table Payload {
        \\  label: string (key);
        \\}
        \\
        \\union AnyItem {
        \\  payload: Payload = 1,
        \\  pos: Common.Node = 2,
        \\  text: string = 3,
        \\}
        \\
        \\table RootMsg {
        \\  a_node: Common.Node;
        \\  b_node: Node;
        \\  opt_hp: short = null;
        \\  opt_perm: Common.Perm = null;
        \\  perms: Common.Perm = "Read Exec";
        \\  ratio: float = 1.5f;
        \\  limit: double = -inf;
        \\  missing: float = nan;
        \\  aligned_bytes: [ubyte] (force_align: 16, flexbuffer);
        \\  nested_buf: [ubyte] (nested_flatbuffer: "Payload");
        \\  name_hash: uint (hash: "fnv1a_32");
        \\  item: AnyItem;
        \\  items: [AnyItem];
        \\}
        \\
        \\rpc_service Storage {
        \\  Put(RootMsg):Payload (streaming: "client", idempotent);
        \\}
        \\
        \\root_type RootMsg;
    ;

    const code = try compileSchemaWithIncludes(std.testing.allocator, main_fbs, &.{
        .{ .path = "sub/common.fbs", .src = common_fbs },
    });
    defer std.testing.allocator.free(code);

    // Escaped file_identifier
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const file_identifier: *const [4]u8 = \"A\\\"BC\";") != null);
    // Scoped namespaces prevent Node collision (no top-level Node alias)
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const Common = struct {") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const App = struct {") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const Node = _root.") == null);
    // Fixed-size array + force_align on Common.Node (coords: 12B + tag: 1B -> aligned to 16B)
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const byte_size: usize = 16;") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const alignment: usize = 16;") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "rt.FixedScalarArray(f32, 3)") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "rt.splatArray(3, f32, 0)") != null);
    // bit_flags shifted values (1, 2, 8) + multi-flag default
    try std.testing.expect(std.mem.indexOf(u8, code, "Read = 1,") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "Write = 2,") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "Exec = 8,") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "@backingInt(_root.Common.Perm.Read)") != null);
    // Optional scalars
    try std.testing.expect(std.mem.indexOf(u8, code, "pub inline fn opt_hp(self: @This()) ?i16") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "addOptionalScalar(i16, 2, args.opt_hp)") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub inline fn opt_perm(self: @This()) ?_root.Common.Perm") != null);
    // Float suffixes & specials
    try std.testing.expect(std.mem.indexOf(u8, code, "getScalar(f32, 5, 1.5)") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "-std.math.inf(f64)") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "std.math.nan(f32)") != null);
    // Attributes: force_align, flexbuffer, nested_flatbuffer, hash, key
    try std.testing.expect(std.mem.indexOf(u8, code, "try v.verifyScalarVector(vt, 8, 1, 16, false);") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const aligned_bytes_is_flexbuffer: bool = true;") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub inline fn nested_bufNested(self: @This()) ?_root.App.Payload") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub inline fn name_hashHash(s: []const u8) u32 { return rt.fnv1a_32(s); }") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub fn lookupByKey(vec: rt.TableVector(@This()), key: []const u8) ?@This()") != null);
    // Non-table union variants (struct + string)
    try std.testing.expect(std.mem.indexOf(u8, code, "pos: _root.Common.Node,") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "text: []const u8,") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "try v.verifyUnionStruct(vt, 12, _root.Common.Node.byte_size, _root.Common.Node.alignment, true)") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "try v.verifyString(vt, 12, true)") != null);
    // rpc_service
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const Storage = struct {") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const streaming: rt.RpcStreaming = .client;") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const idempotent: bool = true;") != null);
}

test "v1 codegen avoids table member collisions when fields are named Args, verify, create, etc." {
    const schema =
        \\table Event {
        \\  Args: [int];
        \\}
    ;
    const code = try compileSchema(std.testing.allocator, schema);
    defer std.testing.allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "pub inline fn Args(self: @This()) ?rt.ScalarVector(i32)") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const BuilderArgs = struct {") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub fn create(b: *rt.Builder, args: BuilderArgs) !rt.Offset") != null);
}
