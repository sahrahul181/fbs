const std = @import("std");

pub const Diagnostic = struct {
    file: []const u8 = "",
    line: u32 = 0,
    token: []const u8 = "",
    msg: []const u8 = "",
    _file_buf: [260]u8 = undefined,
    _token_buf: [128]u8 = undefined,
};

fn copyTrunc(buf: []u8, s: []const u8) []const u8 {
    const n = @min(buf.len, s.len);
    @memcpy(buf[0..n], s[0..n]);
    return buf[0..n];
}

fn setDiag(diag: ?*Diagnostic, file: []const u8, line: u32, token: []const u8, msg: []const u8) void {
    if (diag) |d| {
        d.file = copyTrunc(&d._file_buf, file);
        d.line = line;
        d.token = copyTrunc(&d._token_buf, token);
        d.msg = msg;
    }
}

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
    file: []const u8 = "",
    diag: ?*Diagnostic = null,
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
                if (!closed) {
                    setDiag(self.diag, self.file, self.line, "/*", "unterminated block comment");
                    return error.UnterminatedComment;
                }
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
        self.pos += 1;
        const str_start = self.pos;
        var has_escape = false;
        while (self.pos < self.src.len and self.src[self.pos] != '"') {
            if (self.src[self.pos] == '\n') self.line += 1;
            if (self.src[self.pos] == '\\') {
                has_escape = true;
                self.pos += 1;
                if (self.pos >= self.src.len) {
                    setDiag(self.diag, self.file, line, "\"", "unterminated string literal");
                    return error.UnterminatedString;
                }
            }
            self.pos += 1;
        }
        if (self.pos >= self.src.len) {
            setDiag(self.diag, self.file, line, "\"", "unterminated string literal");
            return error.UnterminatedString;
        }
        const raw = self.src[str_start..self.pos];
        self.pos += 1;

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
                    if (i + 2 >= raw.len) {
                        setDiag(self.diag, self.file, line, "\\x", "invalid \\xHH escape sequence");
                        return error.InvalidEscapeSequence;
                    }
                    const hi = hexDigit(raw[i + 1]) orelse {
                        setDiag(self.diag, self.file, line, "\\x", "invalid hex digit in \\xHH escape");
                        return error.InvalidEscapeSequence;
                    };
                    const lo = hexDigit(raw[i + 2]) orelse {
                        setDiag(self.diag, self.file, line, "\\x", "invalid hex digit in \\xHH escape");
                        return error.InvalidEscapeSequence;
                    };
                    try decoded.append(self.arena, (hi << 4) | lo);
                    i += 2;
                },
                'u' => {
                    if (i + 4 >= raw.len) {
                        setDiag(self.diag, self.file, line, "\\u", "invalid \\uXXXX unicode escape");
                        return error.InvalidEscapeSequence;
                    }
                    var cp: u21 = 0;
                    for (1..5) |k| {
                        cp = (cp << 4) | (hexDigit(raw[i + k]) orelse {
                            setDiag(self.diag, self.file, line, "\\u", "invalid hex digit in \\uXXXX escape");
                            return error.InvalidEscapeSequence;
                        });
                    }
                    var u8buf: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(cp, &u8buf) catch {
                        setDiag(self.diag, self.file, line, "\\u", "invalid unicode codepoint in \\uXXXX escape");
                        return error.InvalidEscapeSequence;
                    };
                    try decoded.appendSlice(self.arena, u8buf[0..n]);
                    i += 4;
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

        setDiag(self.diag, self.file, line, self.src[start .. start + 1], "unexpected character");
        return error.UnexpectedCharacter;
    }
};

const ScalarInfo = struct {
    zig_type: []const u8,
    size: usize,
    default_lit: []const u8,
    is_float: bool = false,
    is_bool: bool = false,
};

fn lookupScalar(name: []const u8) ?ScalarInfo {
    const map = .{
        .{ "bool", ScalarInfo{ .zig_type = "bool", .size = 1, .default_lit = "false", .is_bool = true } },
        .{ "byte", ScalarInfo{ .zig_type = "i8", .size = 1, .default_lit = "0" } },
        .{ "int8", ScalarInfo{ .zig_type = "i8", .size = 1, .default_lit = "0" } },
        .{ "ubyte", ScalarInfo{ .zig_type = "u8", .size = 1, .default_lit = "0" } },
        .{ "uint8", ScalarInfo{ .zig_type = "u8", .size = 1, .default_lit = "0" } },
        .{ "short", ScalarInfo{ .zig_type = "i16", .size = 2, .default_lit = "0" } },
        .{ "int16", ScalarInfo{ .zig_type = "i16", .size = 2, .default_lit = "0" } },
        .{ "ushort", ScalarInfo{ .zig_type = "u16", .size = 2, .default_lit = "0" } },
        .{ "uint16", ScalarInfo{ .zig_type = "u16", .size = 2, .default_lit = "0" } },
        .{ "int", ScalarInfo{ .zig_type = "i32", .size = 4, .default_lit = "0" } },
        .{ "int32", ScalarInfo{ .zig_type = "i32", .size = 4, .default_lit = "0" } },
        .{ "uint", ScalarInfo{ .zig_type = "u32", .size = 4, .default_lit = "0" } },
        .{ "uint32", ScalarInfo{ .zig_type = "u32", .size = 4, .default_lit = "0" } },
        .{ "long", ScalarInfo{ .zig_type = "i64", .size = 8, .default_lit = "0" } },
        .{ "int64", ScalarInfo{ .zig_type = "i64", .size = 8, .default_lit = "0" } },
        .{ "ulong", ScalarInfo{ .zig_type = "u64", .size = 8, .default_lit = "0" } },
        .{ "uint64", ScalarInfo{ .zig_type = "u64", .size = 8, .default_lit = "0" } },
        .{ "float", ScalarInfo{ .zig_type = "f32", .size = 4, .default_lit = "0", .is_float = true } },
        .{ "float32", ScalarInfo{ .zig_type = "f32", .size = 4, .default_lit = "0", .is_float = true } },
        .{ "double", ScalarInfo{ .zig_type = "f64", .size = 8, .default_lit = "0", .is_float = true } },
        .{ "float64", ScalarInfo{ .zig_type = "f64", .size = 8, .default_lit = "0", .is_float = true } },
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
    resolved_idx: usize = 0,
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
    file: []const u8 = "",
    line: u32 = 0,
};

const StructDecl = struct {
    name: []const u8,
    namespace: []const u8,
    fqn: []const u8,
    zig_path: []const u8,
    fields: []FieldDecl,
    force_align: ?usize = null,
    validated: bool = false,
};

const TableDecl = struct {
    name: []const u8,
    namespace: []const u8,
    fqn: []const u8,
    zig_path: []const u8,
    fields: []FieldDecl,
};

const RpcMethodDecl = struct {
    name: []const u8,
    req_type_name: []const u8,
    resp_type_name: []const u8,
    streaming: []const u8 = "none",
    idempotent: bool = false,
    req_table_idx: usize = 0,
    resp_table_idx: usize = 0,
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

fn isZigKeyword(name: []const u8) bool {
    if (std.mem.eql(u8, name, "_")) return true;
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
    for (keywords) |kw| if (std.mem.eql(u8, name, kw)) return true;
    return false;
}

fn fmtIdent(arena: std.mem.Allocator, name: []const u8) ![]const u8 {
    return if (isZigKeyword(name)) arena.print("@\"{s}\"", .{name}) else name;
}

fn makeZigPath(arena: std.mem.Allocator, ns: []const u8, name: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, "_root");
    if (ns.len > 0) {
        var it = std.mem.splitScalar(u8, ns, '.');
        while (it.next()) |seg| {
            try out.append(arena, '.');
            try out.appendSlice(arena, try fmtIdent(arena, seg));
        }
    }
    try out.append(arena, '.');
    try out.appendSlice(arena, try fmtIdent(arena, name));
    return out.toOwnedSlice(arena);
}

fn isPowerOfTwo(v: usize) bool {
    return v > 0 and (v & (v - 1)) == 0;
}

const Parser = struct {
    arena: std.mem.Allocator,
    tokens: []const Token,
    idx: usize = 0,
    current_ns: []const u8 = "",
    file: []const u8 = "",
    diag: ?*Diagnostic = null,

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
        if (t.kind != kind) {
            setDiag(self.diag, self.file, t.line, t.lexeme, "unexpected token");
            return error.UnexpectedToken;
        }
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
                    if (!isPowerOfTwo(fa)) {
                        setDiag(self.diag, self.file, self.peek().line, val, "force_align must be a power of two");
                        return error.InvalidForceAlign;
                    }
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
            const btok = try self.expect(.ident);
            base = lookupScalar(btok.lexeme) orelse {
                setDiag(self.diag, self.file, btok.line, btok.lexeme, "invalid enum base scalar type");
                return error.InvalidEnumBase;
            };
        }
        const attrs = try self.parseAttrs();
        _ = try self.expect(.lbrace);

        var variants: std.ArrayList(EnumVariant) = .empty;
        var next_val: i128 = 0;
        const max_bits: i128 = @intCast(base.size * 8);

        while (self.peek().kind != .rbrace and self.peek().kind != .eof) {
            const vtok = try self.expect(.ident);
            const vname = vtok.lexeme;
            var raw_val = next_val;
            if (self.peek().kind == .eq) {
                _ = self.advance();
                const num = try self.expect(.number);
                raw_val = try std.fmt.parseInt(i128, num.lexeme, 0);
            }
            const emitted_val: i128 = if (attrs.bit_flags) blk: {
                if (raw_val < 0 or raw_val >= max_bits) {
                    setDiag(self.diag, self.file, vtok.line, vname, "bit_flags bit index out of range for enum base type");
                    return error.BitFlagOverflow;
                }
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
        var next_val: u16 = 1;
        while (self.peek().kind != .rbrace and self.peek().kind != .eof) {
            const start_line = self.peek().line;
            const first = try self.parseQualifiedName();
            var alias = shortName(first);
            var tname = first;
            if (self.peek().kind == .colon) {
                _ = self.advance();
                alias = first;
                tname = try self.parseQualifiedName();
            }
            var val: u16 = next_val;
            if (self.peek().kind == .eq) {
                _ = self.advance();
                const num = try self.expect(.number);
                val = std.fmt.parseInt(u16, num.lexeme, 0) catch {
                    setDiag(self.diag, self.file, num.line, num.lexeme, "invalid union variant value");
                    return error.InvalidUnionVariantValue;
                };
            }
            if (val == 0 and std.mem.eql(u8, alias, "NONE")) {
                next_val = 1;
            } else {
                if (val == 0 or val > 255) {
                    setDiag(self.diag, self.file, start_line, alias, "union variant tag must be in 1..255");
                    return error.InvalidUnionVariantValue;
                }
                for (variants.items) |prev| {
                    if (prev.value == @as(u8, @intCast(val))) {
                        setDiag(self.diag, self.file, start_line, alias, "duplicate union variant tag");
                        return error.DuplicateUnionVariantValue;
                    }
                }
                try variants.append(self.arena, .{
                    .alias = alias,
                    .type_name = tname,
                    .value = @intCast(val),
                });
                next_val = val + 1;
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
            const fname_tok = try self.expect(.ident);
            const fname = fname_tok.lexeme;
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
                    if (n == 0) {
                        setDiag(self.diag, self.file, len_tok.line, len_tok.lexeme, "fixed array length must be > 0");
                        return error.InvalidFixedArrayLength;
                    }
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
                if (self.peek().kind == .ident) {
                    default_raw = try self.parseQualifiedName();
                    default_kind = .ident;
                } else {
                    const tok = self.advance();
                    default_raw = tok.lexeme;
                    default_kind = tok.kind;
                }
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
                .file = self.file,
                .line = fname_tok.line,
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
                if (self.peek().kind == .semicolon) {
                    _ = self.advance();
                    self.current_ns = "";
                } else {
                    const ns = try self.parseQualifiedName();
                    _ = try self.expect(.semicolon);
                    self.current_ns = ns;
                    if (is_main) schema.namespace = ns;
                }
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
                const bad = self.tokens[self.idx - 1];
                setDiag(self.diag, self.file, bad.line, bad.lexeme, "unknown top-level declaration");
                return error.UnknownTopLevelKeyword;
            }
        }
    }
};

fn validateStruct(schema: *Schema, arena: std.mem.Allocator, diag: ?*Diagnostic, st_idx: usize, depth: usize) !void {
    if (schema.structs.items[st_idx].validated) return;
    if (depth > 32) {
        const st = schema.structs.items[st_idx];
        setDiag(diag, "", 0, st.name, "cyclic struct definition");
        return error.CyclicStruct;
    }

    const st_ns = schema.structs.items[st_idx].namespace;
    for (schema.structs.items[st_idx].fields) |*f| {
        if (f.is_vector) {
            setDiag(diag, f.file, f.line, f.name, "vectors are not allowed inside structs");
            return error.VectorInStructNotAllowed;
        }
        const rtype = (try schema.resolveType(arena, st_ns, f.type_name)) orelse {
            setDiag(diag, f.file, f.line, f.type_name, "unknown struct field type");
            return error.InvalidStructFieldType;
        };
        f.resolved_type = rtype;
        switch (rtype) {
            .scalar, .@"enum" => {},
            .@"struct" => |si| try validateStruct(schema, arena, diag, si, depth + 1),
            else => {
                setDiag(diag, f.file, f.line, f.type_name, "invalid field type inside struct");
                return error.InvalidStructFieldType;
            },
        }
    }
    schema.structs.items[st_idx].validated = true;
}

fn resolveSchema(schema: *Schema, arena: std.mem.Allocator, diag: ?*Diagnostic) !void {
    for (0..schema.structs.items.len) |si| {
        try validateStruct(schema, arena, diag, si, 0);
    }

    for (schema.unions.items) |*u| {
        for (u.variants) |*v| {
            const rtype = (try schema.resolveType(arena, u.namespace, v.type_name)) orelse {
                setDiag(diag, "", 0, v.type_name, "unknown union variant type");
                return error.UnknownUnionVariantType;
            };
            switch (rtype) {
                .table => |ti| {
                    v.resolved_kind = .table;
                    v.resolved_idx = ti;
                    v.resolved_zig_type = try arena.print("rt.View({s})", .{schema.tables.items[ti].zig_path});
                },
                .@"struct" => |si| {
                    v.resolved_kind = .@"struct";
                    v.resolved_idx = si;
                    v.resolved_zig_type = try arena.print("rt.StructView({s})", .{schema.structs.items[si].zig_path});
                },
                .string => {
                    v.resolved_kind = .string;
                    v.resolved_zig_type = "[]const u8";
                },
                else => {
                    setDiag(diag, "", 0, v.type_name, "invalid union variant type");
                    return error.InvalidUnionVariantType;
                },
            }
        }
    }

    for (schema.tables.items) |*tbl| {
        var seen_explicit: usize = 0;
        var used_slots: std.ArrayList(u16) = .empty;
        var next_id: u16 = 0;

        for (tbl.fields) |*f| {
            if (f.fixed_len != null) {
                setDiag(diag, f.file, f.line, f.name, "fixed-size arrays are only allowed inside structs");
                return error.FixedArrayInTableNotAllowed;
            }
            const rtype = (try schema.resolveType(arena, tbl.namespace, f.type_name)) orelse {
                setDiag(diag, f.file, f.line, f.type_name, "unknown table field type");
                return error.UnknownFieldType;
            };
            f.resolved_type = rtype;

            const is_union = rtype == .@"union";
            if (f.explicit_id != null) seen_explicit += 1;
            const slot: u16 = if (f.explicit_id) |eid| blk: {
                if (is_union and eid == 0) {
                    setDiag(diag, f.file, f.line, f.name, "union field cannot have explicit id 0");
                    return error.InvalidUnionId;
                }
                break :blk if (is_union) eid - 1 else eid;
            } else next_id;

            const span: u16 = if (is_union) 2 else 1;
            for (0..span) |k| {
                const s = slot + @as(u16, @intCast(k));
                for (used_slots.items) |prev| {
                    if (prev == s) {
                        setDiag(diag, f.file, f.line, f.name, "duplicate or overlapping field id");
                        return error.DuplicateFieldId;
                    }
                }
                try used_slots.append(arena, s);
            }
            next_id = slot + span;

            if (f.default_raw) |def| {
                if (f.default_kind == .ident and std.mem.eql(u8, def, "null")) {
                    if (!f.is_vector and (rtype == .scalar or rtype == .@"enum")) {
                        f.is_optional_scalar = true;
                    } else {
                        setDiag(diag, f.file, f.line, f.name, "only scalar and enum fields can default to null");
                        return error.InvalidDefaultValue;
                    }
                }
            }

            if (f.is_key) {
                const valid_key = !f.is_vector and !f.is_optional_scalar and
                    (rtype == .scalar or rtype == .@"enum" or rtype == .string);
                if (!valid_key) {
                    setDiag(diag, f.file, f.line, f.name, "(key) is only valid on non-optional scalar, enum, or string fields");
                    return error.InvalidKeyField;
                }
            }

            if (f.nested_flatbuffer) |nf_name| {
                const is_byte_vec = f.is_vector and switch (rtype) {
                    .scalar => |sc| std.mem.eql(u8, sc.zig_type, "u8"),
                    else => false,
                };
                if (!is_byte_vec) {
                    setDiag(diag, f.file, f.line, f.name, "(nested_flatbuffer) is only valid on [ubyte]/[uint8] fields");
                    return error.InvalidNestedFlatbufferField;
                }
                const nf_type = (try schema.resolveType(arena, tbl.namespace, nf_name)) orelse {
                    setDiag(diag, f.file, f.line, nf_name, "unknown nested_flatbuffer table type");
                    return error.UnknownFieldType;
                };
                switch (nf_type) {
                    .table => |ti| f.nested_table_idx = ti,
                    else => {
                        setDiag(diag, f.file, f.line, nf_name, "nested_flatbuffer target must be a table");
                        return error.InvalidNestedFlatbufferType;
                    },
                }
            }
        }

        if (seen_explicit != 0 and seen_explicit != tbl.fields.len) {
            const bad_f = tbl.fields[0];
            setDiag(diag, bad_f.file, bad_f.line, tbl.name, "cannot mix explicit (id: N) and implicit field ids in a table");
            return error.MixedExplicitAndImplicitIds;
        }
    }

    for (schema.rpc_services.items) |*svc| {
        for (svc.methods) |*m| {
            const req_t = (try schema.resolveType(arena, svc.namespace, m.req_type_name)) orelse {
                setDiag(diag, "", 0, m.req_type_name, "unknown RPC request type");
                return error.UnknownFieldType;
            };
            const resp_t = (try schema.resolveType(arena, svc.namespace, m.resp_type_name)) orelse {
                setDiag(diag, "", 0, m.resp_type_name, "unknown RPC response type");
                return error.UnknownFieldType;
            };
            switch (req_t) {
                .table => |ti| {
                    m.req_table_idx = ti;
                    m.req_zig_path = schema.tables.items[ti].zig_path;
                },
                else => {
                    setDiag(diag, "", 0, m.req_type_name, "RPC request type must be a table");
                    return error.InvalidRpcMessageType;
                },
            }
            switch (resp_t) {
                .table => |ti| {
                    m.resp_table_idx = ti;
                    m.resp_zig_path = schema.tables.items[ti].zig_path;
                },
                else => {
                    setDiag(diag, "", 0, m.resp_type_name, "RPC response type must be a table");
                    return error.InvalidRpcMessageType;
                },
            }
        }
    }

    if (schema.root_type_raw) |rt_raw| {
        const resolved = (try schema.resolveType(arena, schema.root_type_ns, rt_raw)) orelse {
            setDiag(diag, "", 0, rt_raw, "unknown root_type");
            return error.UnknownRootType;
        };
        switch (resolved) {
            .table => |ti| schema.root_type_table_idx = ti,
            else => {
                setDiag(diag, "", 0, rt_raw, "root_type must be a table");
                return error.InvalidRootType;
            },
        }
    }
}

// --- Optional Reachability Filter (--only) ---

const Reachable = struct {
    enums: []bool,
    unions: []bool,
    structs: []bool,
    tables: []bool,
    rpcs: []bool,
};

const WorkItem = union(enum) {
    @"enum": usize,
    @"union": usize,
    @"struct": usize,
    table: usize,
    rpc: usize,
};

fn computeReachable(arena: std.mem.Allocator, schema: *const Schema, only_roots: []const []const u8, diag: ?*Diagnostic) !Reachable {
    const r: Reachable = .{
        .enums = try arena.alloc(bool, schema.enums.items.len),
        .unions = try arena.alloc(bool, schema.unions.items.len),
        .structs = try arena.alloc(bool, schema.structs.items.len),
        .tables = try arena.alloc(bool, schema.tables.items.len),
        .rpcs = try arena.alloc(bool, schema.rpc_services.items.len),
    };

    if (only_roots.len == 0) {
        @memset(r.enums, true);
        @memset(r.unions, true);
        @memset(r.structs, true);
        @memset(r.tables, true);
        @memset(r.rpcs, true);
        return r;
    }

    @memset(r.enums, false);
    @memset(r.unions, false);
    @memset(r.structs, false);
    @memset(r.tables, false);
    @memset(r.rpcs, false);

    var queue: std.ArrayList(WorkItem) = .empty;

    for (only_roots) |root_name| {
        var matched = false;
        for (schema.tables.items, 0..) |t, i| {
            if (std.mem.eql(u8, t.fqn, root_name) or std.mem.eql(u8, t.name, root_name)) {
                try queue.append(arena, .{ .table = i });
                matched = true;
            }
        }
        for (schema.structs.items, 0..) |s, i| {
            if (std.mem.eql(u8, s.fqn, root_name) or std.mem.eql(u8, s.name, root_name)) {
                try queue.append(arena, .{ .@"struct" = i });
                matched = true;
            }
        }
        for (schema.unions.items, 0..) |u, i| {
            if (std.mem.eql(u8, u.fqn, root_name) or std.mem.eql(u8, u.name, root_name)) {
                try queue.append(arena, .{ .@"union" = i });
                matched = true;
            }
        }
        for (schema.enums.items, 0..) |e, i| {
            if (std.mem.eql(u8, e.fqn, root_name) or std.mem.eql(u8, e.name, root_name)) {
                try queue.append(arena, .{ .@"enum" = i });
                matched = true;
            }
        }
        for (schema.rpc_services.items, 0..) |svc, i| {
            if (std.mem.eql(u8, svc.fqn, root_name) or std.mem.eql(u8, svc.name, root_name)) {
                try queue.append(arena, .{ .rpc = i });
                matched = true;
            }
        }
        if (!matched) {
            setDiag(diag, "", 0, root_name, "unknown --only root type");
            return error.UnknownOnlyRoot;
        }
    }

    var head: usize = 0;
    while (head < queue.items.len) : (head += 1) {
        switch (queue.items[head]) {
            .@"enum" => |i| r.enums[i] = true,
            .@"struct" => |i| {
                if (r.structs[i]) continue;
                r.structs[i] = true;
                for (schema.structs.items[i].fields) |f| {
                    switch (f.resolved_type) {
                        .@"enum" => |ei| try queue.append(arena, .{ .@"enum" = ei }),
                        .@"struct" => |si| try queue.append(arena, .{ .@"struct" = si }),
                        else => {},
                    }
                }
            },
            .@"union" => |i| {
                if (r.unions[i]) continue;
                r.unions[i] = true;
                for (schema.unions.items[i].variants) |v| {
                    switch (v.resolved_kind) {
                        .table => try queue.append(arena, .{ .table = v.resolved_idx }),
                        .@"struct" => try queue.append(arena, .{ .@"struct" = v.resolved_idx }),
                        .string => {},
                    }
                }
            },
            .table => |i| {
                if (r.tables[i]) continue;
                r.tables[i] = true;
                for (schema.tables.items[i].fields) |f| {
                    if (f.deprecated) continue;
                    switch (f.resolved_type) {
                        .@"enum" => |ei| try queue.append(arena, .{ .@"enum" = ei }),
                        .@"struct" => |si| try queue.append(arena, .{ .@"struct" = si }),
                        .table => |ti| try queue.append(arena, .{ .table = ti }),
                        .@"union" => |ui| try queue.append(arena, .{ .@"union" = ui }),
                        else => {},
                    }
                    if (f.nested_table_idx) |nti| try queue.append(arena, .{ .table = nti });
                }
            },
            .rpc => |i| {
                if (r.rpcs[i]) continue;
                r.rpcs[i] = true;
                for (schema.rpc_services.items[i].methods) |m| {
                    try queue.append(arena, .{ .table = m.req_table_idx });
                    try queue.append(arena, .{ .table = m.resp_table_idx });
                }
            },
        }
    }

    return r;
}

// --- Literal Formatting & Code Emission ---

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
                en.base_type.zig_type, en.zig_path, try fmtIdent(arena, shortName(flag_name)),
            }));
            count += 1;
        }
        if (count == 0) return "@fromBackingInt(0)";
        return arena.print("@fromBackingInt({s})", .{expr.items});
    }
    return arena.print(".{s}", .{try fmtIdent(arena, shortName(raw))});
}

fn validHashAlgo(algo: []const u8) bool {
    return std.mem.eql(u8, algo, "fnv1_32") or
        std.mem.eql(u8, algo, "fnv1a_32") or
        std.mem.eql(u8, algo, "fnv1_64") or
        std.mem.eql(u8, algo, "fnv1a_64");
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
        if (isZigKeyword(name)) {
            try self.print("@\"{s}\"", .{name});
            return;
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
    try out.writeIndent();
    try out.write("pub const ");
    try out.writeIdent(en.name);
    try out.print(" = enum({s}) {{\n", .{en.base_type.zig_type});
    out.indent += 1;
    for (en.variants) |v| {
        try out.writeIndent();
        try out.writeIdent(v.name);
        try out.print(" = {d},\n", .{v.value});
    }
    try out.line("_,");
    if (en.is_bit_flags) {
        try out.line("pub const is_bit_flags = true;");
        try out.printLine("pub inline fn bits(self: @This()) {s} {{ return @backingInt(self); }}", .{en.base_type.zig_type});
        try out.line("pub inline fn merge(a: @This(), b: @This()) @This() { return @fromBackingInt(@backingInt(a) | @backingInt(b)); }");
        try out.line("pub inline fn has(self: @This(), flag: @This()) bool { return (@backingInt(self) & @backingInt(flag)) == @backingInt(flag); }");
    }
    out.indent -= 1;
    try out.line("};\n");
}

fn emitUnion(out: *Emitter, arena: std.mem.Allocator, u: UnionDecl) !void {
    const tag_name = try arena.print("{s}Tag", .{u.name});
    const tag_path = try makeZigPath(arena, u.namespace, tag_name);

    try out.writeIndent();
    try out.write("pub const ");
    try out.writeIdent(tag_name);
    try out.write(" = enum(u8) {\n");
    out.indent += 1;
    try out.line("NONE = 0,");
    for (u.variants) |v| {
        try out.writeIndent();
        try out.writeIdent(v.alias);
        try out.print(" = {d},\n", .{v.value});
    }
    try out.line("_,");
    out.indent -= 1;
    try out.line("};");

    try out.writeIndent();
    try out.write("pub const ");
    try out.writeIdent(u.name);
    try out.write(" = union(enum) {\n");
    out.indent += 1;
    for (u.variants) |v| {
        try out.writeIndent();
        try out.writeIdent(v.alias);
        try out.print(": {s},\n", .{v.resolved_zig_type});
    }
    try out.printLine("pub const Tag = {s};", .{tag_path});
    out.indent -= 1;
    try out.line("};\n");
}

fn emitStruct(out: *Emitter, schema: *const Schema, st: StructDecl) !void {
    try out.writeIndent();
    try out.write("pub const ");
    try out.writeIdent(st.name);
    try out.write(" = struct {\n");
    out.indent += 1;
    for (st.fields) |f| {
        try out.writeIndent();
        try out.writeIdent(f.name);
        if (f.fixed_len) |n| {
            switch (f.resolved_type) {
                .scalar => |sc| try out.print(": [{d}]{s} = rt.splatArray({d}, {s}, {s}),\n", .{ n, sc.zig_type, n, sc.zig_type, sc.default_lit }),
                .@"enum" => |ei| {
                    const en = schema.enums.items[ei];
                    try out.print(": [{d}]{s} = rt.splatArray({d}, {s}, @fromBackingInt(0)),\n", .{ n, en.zig_path, n, en.zig_path });
                },
                .@"struct" => |si| {
                    const nested = schema.structs.items[si];
                    try out.print(": [{d}]{s} = rt.splatArray({d}, {s}, .{{}}),\n", .{ n, nested.zig_path, n, nested.zig_path });
                },
                else => unreachable,
            }
        } else {
            switch (f.resolved_type) {
                .scalar => |sc| try out.print(": {s} = {s},\n", .{ sc.zig_type, sc.default_lit }),
                .@"enum" => |ei| try out.print(": {s} = @fromBackingInt(0),\n", .{schema.enums.items[ei].zig_path}),
                .@"struct" => |si| try out.print(": {s} = .{{}},\n", .{schema.structs.items[si].zig_path}),
                else => unreachable,
            }
        }
    }
    if (st.force_align) |fa| {
        try out.printLine("pub const _fbs = .{{ .kind = .@\"struct\", .force_align = {d} }};", .{fa});
    } else {
        try out.line("pub const _fbs = .{ .kind = .@\"struct\" };");
    }
    out.indent -= 1;
    try out.line("};\n");
}

fn emitTable(out: *Emitter, arena: std.mem.Allocator, schema: *const Schema, tbl_idx: usize) !void {
    const tbl = schema.tables.items[tbl_idx];
    try out.writeIndent();
    try out.write("pub const ");
    try out.writeIdent(tbl.name);
    try out.write(" = struct {\n");
    out.indent += 1;

    var has_required = false;
    var has_ids = false;
    var has_force_align = false;
    var has_flexbuffer = false;
    var has_hash = false;
    var has_nested = false;
    var key_field: ?[]const u8 = null;

    for (tbl.fields) |f| {
        try out.writeIndent();
        try out.writeIdent(f.name);
        if (f.deprecated) {
            if (f.resolved_type == .@"union") {
                try out.write(": rt.DeprecatedUnion = .{},\n");
            } else {
                try out.write(": rt.Deprecated = .{},\n");
            }
            if (f.explicit_id != null) has_ids = true;
            continue;
        }

        if (f.required) has_required = true;
        if (f.explicit_id != null) has_ids = true;
        if (f.force_align != null) has_force_align = true;
        if (f.is_flexbuffer) has_flexbuffer = true;
        if (f.hash_algo != null and validHashAlgo(f.hash_algo.?)) has_hash = true;
        if (f.nested_table_idx != null) has_nested = true;
        if (f.is_key and !f.is_vector and !f.is_optional_scalar and key_field == null) key_field = f.name;

        if (!f.is_vector) {
            switch (f.resolved_type) {
                .scalar => |sc| {
                    if (f.is_optional_scalar) {
                        try out.print(": ?{s} = null,\n", .{sc.zig_type});
                    } else {
                        const def = try formatScalarDefault(arena, sc, f.default_raw);
                        try out.print(": {s} = {s},\n", .{ sc.zig_type, def });
                    }
                },
                .@"enum" => |ei| {
                    const en = schema.enums.items[ei];
                    if (f.is_optional_scalar) {
                        try out.print(": ?{s} = null,\n", .{en.zig_path});
                    } else {
                        const def = try formatEnumDefault(arena, en, f);
                        try out.print(": {s} = {s},\n", .{ en.zig_path, def });
                    }
                },
                .string => try out.write(": rt.Str = .none,\n"),
                .@"struct" => |si| try out.print(": ?{s} = null,\n", .{schema.structs.items[si].zig_path}),
                .table => |ti| try out.print(": rt.Ref({s}) = .none,\n", .{schema.tables.items[ti].zig_path}),
                .@"union" => |ui| try out.print(": rt.Union({s}) = .none,\n", .{schema.unions.items[ui].zig_path}),
                .unresolved => return error.UnknownFieldType,
            }
        } else {
            switch (f.resolved_type) {
                .scalar => |sc| {
                    if (std.mem.eql(u8, sc.zig_type, "u8")) {
                        try out.write(": rt.Bytes = .none,\n");
                    } else {
                        try out.print(": rt.Vec({s}) = .none,\n", .{sc.zig_type});
                    }
                },
                .@"enum" => |ei| try out.print(": rt.Vec({s}) = .none,\n", .{schema.enums.items[ei].zig_path}),
                .string => try out.write(": rt.Vec(rt.Str) = .none,\n"),
                .@"struct" => |si| try out.print(": rt.Vec({s}) = .none,\n", .{schema.structs.items[si].zig_path}),
                .table => |ti| try out.print(": rt.Vec({s}) = .none,\n", .{schema.tables.items[ti].zig_path}),
                .@"union" => |ui| try out.print(": rt.UnionVec({s}) = .none,\n", .{schema.unions.items[ui].zig_path}),
                .unresolved => return error.UnknownFieldType,
            }
        }
    }

    // Emit compact single-line _fbs metadata descriptor.
    try out.writeIndent();
    try out.write("pub const _fbs = .{ .kind = .table");

    const is_root = schema.root_type_table_idx != null and schema.root_type_table_idx.? == tbl_idx;
    if (is_root and schema.file_identifier != null) {
        try out.write(", .file_identifier = ");
        try out.writeZigString(schema.file_identifier.?);
    }

    if (has_required) {
        try out.write(", .required = .{ ");
        var first = true;
        for (tbl.fields) |f| {
            if (f.deprecated or !f.required) continue;
            if (!first) try out.write(", ");
            try out.write(".");
            try out.writeIdent(f.name);
            first = false;
        }
        try out.write(" }");
    }

    if (has_ids) {
        try out.write(", .ids = .{ ");
        var first = true;
        for (tbl.fields) |f| {
            const eid = f.explicit_id orelse continue;
            if (!first) try out.write(", ");
            try out.write(".");
            try out.writeIdent(f.name);
            try out.print(" = {d}", .{eid});
            first = false;
        }
        try out.write(" }");
    }

    if (key_field) |kf| {
        try out.write(", .key = .");
        try out.writeIdent(kf);
    }

    if (has_force_align) {
        try out.write(", .force_align = .{ ");
        var first = true;
        for (tbl.fields) |f| {
            if (f.deprecated) continue;
            const fa = f.force_align orelse continue;
            if (!first) try out.write(", ");
            try out.write(".");
            try out.writeIdent(f.name);
            try out.print(" = {d}", .{fa});
            first = false;
        }
        try out.write(" }");
    }

    if (has_flexbuffer) {
        try out.write(", .flexbuffer = .{ ");
        var first = true;
        for (tbl.fields) |f| {
            if (f.deprecated or !f.is_flexbuffer) continue;
            if (!first) try out.write(", ");
            try out.write(".");
            try out.writeIdent(f.name);
            first = false;
        }
        try out.write(" }");
    }

    if (has_hash) {
        try out.write(", .hash = .{ ");
        var first = true;
        for (tbl.fields) |f| {
            if (f.deprecated) continue;
            const algo = f.hash_algo orelse continue;
            if (!validHashAlgo(algo)) continue;
            if (!first) try out.write(", ");
            try out.write(".");
            try out.writeIdent(f.name);
            try out.print(" = rt.HashAlgo.{s}", .{algo});
            first = false;
        }
        try out.write(" }");
    }

    if (has_nested) {
        try out.write(", .nested = .{ ");
        var first = true;
        for (tbl.fields) |f| {
            if (f.deprecated) continue;
            const nti = f.nested_table_idx orelse continue;
            if (!first) try out.write(", ");
            try out.write(".");
            try out.writeIdent(f.name);
            try out.print(" = {s}", .{schema.tables.items[nti].zig_path});
            first = false;
        }
        try out.write(" }");
    }

    try out.write(" };\n");
    out.indent -= 1;
    try out.line("};\n");
}

fn emitRpcService(out: *Emitter, svc: RpcServiceDecl) !void {
    try out.writeIndent();
    try out.write("pub const ");
    try out.writeIdent(svc.name);
    try out.write(" = struct {\n");
    out.indent += 1;
    try out.writeIndent();
    try out.write("pub const service_name: []const u8 = ");
    try out.writeZigString(svc.fqn);
    try out.write(";\n");

    for (svc.methods) |m| {
        try out.writeIndent();
        try out.write("pub const ");
        try out.writeIdent(m.name);
        try out.print(" = struct {{ pub const Request = {s}; pub const Response = {s}; pub const streaming: rt.RpcStreaming = {s}; pub const idempotent: bool = {s}; }};\n", .{
            m.req_zig_path,
            m.resp_zig_path,
            rpcStreamingVariant(m.streaming),
            if (m.idempotent) "true" else "false",
        });
    }
    out.indent -= 1;
    try out.line("};\n");
}

fn emitNsNode(out: *Emitter, arena: std.mem.Allocator, schema: *const Schema, node: *const NsNode) !void {
    for (node.enum_indices.items) |ei| try emitEnum(out, schema.enums.items[ei]);
    for (node.union_indices.items) |ui| try emitUnion(out, arena, schema.unions.items[ui]);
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

fn countShortName(schema: *const Schema, reach: Reachable, root_ns: *const NsNode, target: []const u8) usize {
    var count: usize = 0;
    if (isReservedTopLevel(target)) return 2;
    for (root_ns.children.items) |ch| {
        if (std.mem.eql(u8, ch.name, target)) count += 1;
    }
    for (schema.enums.items, 0..) |e, i| if (reach.enums[i] and std.mem.eql(u8, e.name, target)) {
        count += 1;
    };
    for (schema.structs.items, 0..) |s, i| if (reach.structs[i] and std.mem.eql(u8, s.name, target)) {
        count += 1;
    };
    for (schema.tables.items, 0..) |t, i| if (reach.tables[i] and std.mem.eql(u8, t.name, target)) {
        count += 1;
    };
    for (schema.rpc_services.items, 0..) |r, i| if (reach.rpcs[i] and std.mem.eql(u8, r.name, target)) {
        count += 1;
    };
    for (schema.unions.items, 0..) |u, i| {
        if (!reach.unions[i]) continue;
        if (std.mem.eql(u8, u.name, target)) count += 1;
        if (target.len == u.name.len + 3 and std.mem.startsWith(u8, target, u.name) and std.mem.endsWith(u8, target, "Tag")) {
            count += 1;
        }
    }
    return count;
}

fn emitZig(gpa: std.mem.Allocator, arena: std.mem.Allocator, schema: *const Schema, reach: Reachable, diag: ?*Diagnostic) ![]u8 {
    var out: Emitter = .{ .gpa = gpa };
    errdefer out.deinit();

    try out.line("// Generated by fbs_gen (v2 declarative schema). Do not edit.");
    try out.line("const std = @import(\"std\");");
    try out.line("pub const rt = @import(\"fbs_rt\");");
    try out.line("const _root = @This();\n");

    if (schema.namespace) |ns| try out.printLine("// namespace {s}", .{ns});
    if (schema.file_identifier) |fid| {
        if (fid.len != 4) {
            setDiag(diag, "", 0, fid, "file_identifier must be exactly 4 bytes");
            return error.InvalidFileIdentifierLength;
        }
        try out.write("pub const file_identifier: *const [4]u8 = ");
        try out.writeZigString(fid);
        try out.write(";\n");
    }
    if (schema.root_type_table_idx) |ti| {
        if (reach.tables[ti]) {
            try out.printLine("pub const Root = {s};", .{schema.tables.items[ti].zig_path});
        }
    }
    try out.write("\n");

    var root_ns: NsNode = .{ .name = "" };
    for (schema.enums.items, 0..) |e, i| {
        if (!reach.enums[i]) continue;
        const node = try root_ns.getOrCreatePath(arena, e.namespace);
        try node.enum_indices.append(arena, i);
    }
    for (schema.unions.items, 0..) |u, i| {
        if (!reach.unions[i]) continue;
        const node = try root_ns.getOrCreatePath(arena, u.namespace);
        try node.union_indices.append(arena, i);
    }
    for (schema.structs.items, 0..) |s, i| {
        if (!reach.structs[i]) continue;
        const node = try root_ns.getOrCreatePath(arena, s.namespace);
        try node.struct_indices.append(arena, i);
    }
    for (schema.tables.items, 0..) |t, i| {
        if (!reach.tables[i]) continue;
        const node = try root_ns.getOrCreatePath(arena, t.namespace);
        try node.table_indices.append(arena, i);
    }
    for (schema.rpc_services.items, 0..) |r, i| {
        if (!reach.rpcs[i]) continue;
        const node = try root_ns.getOrCreatePath(arena, r.namespace);
        try node.rpc_indices.append(arena, i);
    }

    try emitNsNode(&out, arena, schema, &root_ns);

    // Re-export unique short names from nested namespaces at top level.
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

    for (schema.enums.items, 0..) |e, i| {
        if (reach.enums[i] and e.namespace.len > 0 and countShortName(schema, reach, &root_ns, e.name) == 1) {
            try emitAlias(&out, &emitted_alias_header, e.name, e.zig_path);
        }
    }
    for (schema.unions.items, 0..) |u, i| {
        if (reach.unions[i] and u.namespace.len > 0) {
            const tag_short = try arena.print("{s}Tag", .{u.name});
            if (countShortName(schema, reach, &root_ns, tag_short) == 1) {
                const tag_path = try makeZigPath(arena, u.namespace, tag_short);
                try emitAlias(&out, &emitted_alias_header, tag_short, tag_path);
            }
            if (countShortName(schema, reach, &root_ns, u.name) == 1) {
                try emitAlias(&out, &emitted_alias_header, u.name, u.zig_path);
            }
        }
    }
    for (schema.structs.items, 0..) |s, i| {
        if (reach.structs[i] and s.namespace.len > 0 and countShortName(schema, reach, &root_ns, s.name) == 1) {
            try emitAlias(&out, &emitted_alias_header, s.name, s.zig_path);
        }
    }
    for (schema.tables.items, 0..) |t, i| {
        if (reach.tables[i] and t.namespace.len > 0 and countShortName(schema, reach, &root_ns, t.name) == 1) {
            try emitAlias(&out, &emitted_alias_header, t.name, t.zig_path);
        }
    }
    for (schema.rpc_services.items, 0..) |r, i| {
        if (reach.rpcs[i] and r.namespace.len > 0 and countShortName(schema, reach, &root_ns, r.name) == 1) {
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

pub const CompileOptions = struct {
    virtual_files: []const VirtualFile = &.{},
    only_roots: []const []const u8 = &.{},
    diag: ?*Diagnostic = null,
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
    diag: ?*Diagnostic,
) !void {
    for (visited.items) |v| {
        if (std.mem.eql(u8, v, norm_path)) return;
    }
    try visited.append(arena, norm_path);

    var lex: Lexer = .{ .arena = arena, .src = src, .file = norm_path, .diag = diag };
    var tokens: std.ArrayList(Token) = .empty;
    while (true) {
        const tok = try lex.next();
        try tokens.append(arena, tok);
        if (tok.kind == .eof) break;
    }

    var includes: std.ArrayList([]const u8) = .empty;
    var parser: Parser = .{ .arena = arena, .tokens = tokens.items, .file = norm_path, .diag = diag };
    try parser.parseFileInto(schema, &includes, is_main);

    for (includes.items) |inc_path| {
        const resolved = loader.load(arena, cur_dir, inc_path) catch |err| {
            setDiag(diag, norm_path, 0, inc_path, "included file not found");
            return err;
        };
        try parseRecursive(arena, schema, visited, loader, resolved.norm_path, resolved.dir, resolved.src, false, diag);
    }
}

pub fn compileSchema(gpa: std.mem.Allocator, src: []const u8, opts: CompileOptions) ![]u8 {
    var arena_impl: std.heap.ArenaAllocator = .init(gpa);
    defer arena_impl.deinit();
    const arena = arena_impl.allocator();

    var schema: Schema = .{};
    var visited: std.ArrayList([]const u8) = .empty;
    const loader: Loader = if (opts.virtual_files.len == 0) .none else .{ .virtual = opts.virtual_files };
    try parseRecursive(arena, &schema, &visited, loader, "<root>", "", src, true, opts.diag);
    try resolveSchema(&schema, arena, opts.diag);
    const reach = try computeReachable(arena, &schema, opts.only_roots, opts.diag);
    return emitZig(gpa, arena, &schema, reach, opts.diag);
}

pub fn compileSchemaFile(
    gpa: std.mem.Allocator,
    io: std.Io,
    input_path: []const u8,
    include_dirs: []const []const u8,
    only_roots: []const []const u8,
    diag: ?*Diagnostic,
) ![]u8 {
    var arena_impl: std.heap.ArenaAllocator = .init(gpa);
    defer arena_impl.deinit();
    const arena = arena_impl.allocator();

    const norm = try normalizePath(arena, input_path);
    const src = try std.Io.Dir.cwd().readFileAlloc(io, norm, arena, .limited(64 * 1024 * 1024));

    var schema: Schema = .{};
    var visited: std.ArrayList([]const u8) = .empty;
    const loader: Loader = .{ .fs = .{ .io = io, .include_dirs = include_dirs } };
    try parseRecursive(arena, &schema, &visited, loader, norm, dirName(norm), src, true, diag);
    try resolveSchema(&schema, arena, diag);
    const reach = try computeReachable(arena, &schema, only_roots, diag);
    return emitZig(gpa, arena, &schema, reach, diag);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);

    var in_path: ?[]const u8 = null;
    var out_path: ?[]const u8 = null;
    var include_dirs: std.ArrayList([]const u8) = .empty;
    var only_roots: std.ArrayList([]const u8) = .empty;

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
        } else if (std.mem.eql(u8, arg, "--only") and i + 1 < args.len) {
            i += 1;
            var it = std.mem.tokenizeScalar(u8, args[i], ',');
            while (it.next()) |name| try only_roots.append(arena, name);
        } else if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            try std.Io.File.stdout().writeStreamingAll(
                io,
                "Usage: fbs_gen <schema.fbs> [-I <dir> ...] [--only TypeA,TypeB] [-o <out.zig>]\n",
            );
            return;
        } else {
            in_path = arg;
        }
    }

    const input = in_path orelse {
        std.debug.print("Usage: fbs_gen <schema.fbs> [-I <dir> ...] [--only TypeA,TypeB] [-o <out.zig>]\n", .{});
        return error.MissingInput;
    };

    var diag: Diagnostic = .{};
    const zig_code = compileSchemaFile(gpa, io, input, include_dirs.items, only_roots.items, &diag) catch |err| {
        if (diag.msg.len > 0) {
            std.debug.print("{s}:{d}: error: {s} (near '{s}')\n", .{ diag.file, diag.line, diag.msg, diag.token });
        }
        return err;
    };
    defer gpa.free(zig_code);

    if (out_path) |path| {
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = zig_code });
    } else {
        try std.Io.File.stdout().writeStreamingAll(io, zig_code);
    }
}

test "v2 codegen emits compact declarative types, includes, attributes, and --only tree-shaking" {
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
        \\table UnusedTable {
        \\  x: int;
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
        \\  perms: Common.Perm = "Read Exec";
        \\  ratio: float = 1.5f;
        \\  limit: double = -inf;
        \\  missing: float = nan;
        \\  old_field: int (deprecated);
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

    const code = try compileSchema(std.testing.allocator, main_fbs, .{
        .virtual_files = &.{.{ .path = "sub/common.fbs", .src = common_fbs }},
        .only_roots = &.{"Storage"},
    });
    defer std.testing.allocator.free(code);

    // UnusedTable was tree-shaken out by --only Storage.
    try std.testing.expect(std.mem.indexOf(u8, code, "UnusedTable") == null);
    // Escaped file_identifier + scoped namespaces without colliding Node alias.
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const file_identifier: *const [4]u8 = \"A\\\"BC\";") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const Node = _root.") == null);
    // Declarative struct + fixed array + force_align.
    try std.testing.expect(std.mem.indexOf(u8, code, "coords: [3]f32 = rt.splatArray(3, f32, 0),") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const _fbs = .{ .kind = .@\"struct\", .force_align = 16 };") != null);
    // Declarative table fields & metadata.
    try std.testing.expect(std.mem.indexOf(u8, code, "opt_hp: ?i16 = null,") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "ratio: f32 = 1.5,") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "limit: f64 = -std.math.inf(f64),") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "missing: f32 = std.math.nan(f32),") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "old_field: rt.Deprecated = .{},") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "item: rt.Union(_root.App.AnyItem) = .none,") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "items: rt.UnionVec(_root.App.AnyItem) = .none,") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, ".force_align = .{ .aligned_bytes = 16 }") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, ".hash = .{ .name_hash = rt.HashAlgo.fnv1a_32 }") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, ".nested = .{ .nested_buf = _root.App.Payload }") != null);
    // Non-table union variants.
    try std.testing.expect(std.mem.indexOf(u8, code, "pos: rt.StructView(_root.Common.Node),") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "text: []const u8,") != null);
    // rpc_service preserved.
    try std.testing.expect(std.mem.indexOf(u8, code, "pub const Storage = struct {") != null);
}

test "v2 codegen: qualified enum defaults, unicode escapes, keyword/_ escaping, slot validation, and diagnostics" {
    const fbs =
        \\namespace test.Ns;
        \\file_identifier "\u0041\u0042CD";
        \\enum Color : ubyte {
        \\  _ = 0,
        \\  type = 1,
        \\  Blue = 2,
        \\}
        \\table T {
        \\  c1: Color = Color.Blue;
        \\  c2: Color = test.Ns.Color.type;
        \\  c3: Color = _;
        \\}
        \\root_type T;
    ;
    const code = try compileSchema(std.testing.allocator, fbs, .{});
    defer std.testing.allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "\"ABCD\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "@\"_\" = 0,") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "@\"type\" = 1,") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "_root.@\"test\".Ns.Color") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "c1: _root.@\"test\".Ns.Color = .Blue,") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "c2: _root.@\"test\".Ns.Color = .@\"type\",") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "c3: _root.@\"test\".Ns.Color = .@\"_\",") != null);

    // Duplicate/overlapping explicit (id: N) with union span = 2
    var diag: Diagnostic = .{};
    const dup_fbs =
        \\table A { x: int; }
        \\union U { A }
        \\table Bad {
        \\  u: U (id: 1);
        \\  clash: int (id: 1);
        \\}
    ;
    try std.testing.expectError(error.DuplicateFieldId, compileSchema(std.testing.allocator, dup_fbs, .{ .diag = &diag }));
    try std.testing.expectEqualStrings("<root>", diag.file);
    try std.testing.expectEqual(@as(u32, 5), diag.line);
    try std.testing.expectEqualStrings("clash", diag.token);

    // Mixed explicit and implicit field ids
    var diag2: Diagnostic = .{};
    const mixed_fbs =
        \\table Mixed {
        \\  a: int (id: 0);
        \\  b: int;
        \\}
    ;
    try std.testing.expectError(error.MixedExplicitAndImplicitIds, compileSchema(std.testing.allocator, mixed_fbs, .{ .diag = &diag2 }));
    try std.testing.expectEqualStrings("Mixed", diag2.token);

    // Keyword declaration names + bare `namespace;` reset + union tag path
    const kw_decl_fbs =
        \\namespace test.Sub;
        \\enum struct : ubyte { A = 1 }
        \\union type { error }
        \\struct align { x: float; }
        \\table error { k: string (key); }
        \\namespace;
        \\table GlobalRoot {
        \\  u: test.Sub.type;
        \\  s: test.Sub.align;
        \\  e: test.Sub.struct = struct.A;
        \\}
        \\rpc_service while {
        \\  Ping(GlobalRoot):test.Sub.error;
        \\}
        \\root_type GlobalRoot;
    ;
    const kw_code = try compileSchema(std.testing.allocator, kw_decl_fbs, .{});
    defer std.testing.allocator.free(kw_code);
    try std.testing.expect(std.mem.indexOf(u8, kw_code, "pub const @\"struct\" = enum(u8)") != null);
    try std.testing.expect(std.mem.indexOf(u8, kw_code, "pub const typeTag = enum(u8)") != null);
    try std.testing.expect(std.mem.indexOf(u8, kw_code, "pub const @\"type\" = union(enum)") != null);
    try std.testing.expect(std.mem.indexOf(u8, kw_code, "pub const Tag = _root.@\"test\".Sub.typeTag;") != null);
    try std.testing.expect(std.mem.indexOf(u8, kw_code, "pub const @\"align\" = struct") != null);
    try std.testing.expect(std.mem.indexOf(u8, kw_code, "pub const @\"while\" = struct") != null);
    try std.testing.expect(std.mem.indexOf(u8, kw_code, "pub const @\"type\" = _root.@\"test\".Sub.@\"type\";") != null);

    // Union tag bounds (255 -> overflow) and duplicate union tag
    var diag3: Diagnostic = .{};
    const u_overflow =
        \\table A { x: int; }
        \\table B { y: int; }
        \\union U { A = 255, B }
    ;
    try std.testing.expectError(error.InvalidUnionVariantValue, compileSchema(std.testing.allocator, u_overflow, .{ .diag = &diag3 }));
    try std.testing.expectEqualStrings("B", diag3.token);

    const u_dup =
        \\table A { x: int; }
        \\table B { y: int; }
        \\union U { A = 2, B = 2 }
    ;
    try std.testing.expectError(error.DuplicateUnionVariantValue, compileSchema(std.testing.allocator, u_dup, .{ .diag = &diag3 }));
    try std.testing.expectEqualStrings("B", diag3.token);

    // Invalid (key) and (nested_flatbuffer) validation
    const bad_key =
        \\struct S { x: int; }
        \\table T { s: S (key); }
    ;
    try std.testing.expectError(error.InvalidKeyField, compileSchema(std.testing.allocator, bad_key, .{ .diag = &diag3 }));
    try std.testing.expectEqualStrings("s", diag3.token);

    const bad_nf =
        \\table Inner { x: int; }
        \\table Outer { raw: string (nested_flatbuffer: "Inner"); }
    ;
    try std.testing.expectError(error.InvalidNestedFlatbufferField, compileSchema(std.testing.allocator, bad_nf, .{ .diag = &diag3 }));
    try std.testing.expectEqualStrings("raw", diag3.token);

    // Lexer & --only diagnostics
    try std.testing.expectError(error.UnterminatedComment, compileSchema(std.testing.allocator, "/* oops", .{ .diag = &diag3 }));
    try std.testing.expectEqualStrings("/*", diag3.token);
    try std.testing.expectError(error.UnterminatedString, compileSchema(std.testing.allocator, "file_identifier \"abc", .{ .diag = &diag3 }));
    try std.testing.expectEqualStrings("\"", diag3.token);
    try std.testing.expectError(error.UnexpectedCharacter, compileSchema(std.testing.allocator, "@", .{ .diag = &diag3 }));
    try std.testing.expectEqualStrings("@", diag3.token);
    try std.testing.expectError(error.UnknownOnlyRoot, compileSchema(std.testing.allocator, "table T { x: int; }", .{ .only_roots = &.{"Missing"}, .diag = &diag3 }));
    try std.testing.expectEqualStrings("Missing", diag3.token);
}
