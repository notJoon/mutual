const std = @import("std");
const base = @import("mutual_base");
const Span = base.Span;

pub const TokenKind = enum {
    eof,
    invalid,

    // Literals & identifiers
    ident,
    int_lit,
    float_lit,
    string_lit,
    char_lit,

    // Keywords
    kw_fn,
    kw_let,
    kw_mut,
    kw_out,
    kw_struct,
    kw_enum,
    kw_trait,
    kw_impl,
    kw_type,
    kw_view,
    kw_linear,
    kw_pinned,
    kw_extern,
    kw_packed,
    kw_static,
    kw_late,
    kw_pub,
    kw_unsafe,
    kw_move,
    kw_for,
    kw_in,
    kw_while,
    kw_loop,
    kw_if,
    kw_else,
    kw_match,
    kw_return,
    kw_break,
    kw_continue,
    kw_become,
    kw_defer,
    kw_errdefer,
    kw_from,
    kw_uses,
    kw_dyn,
    kw_where,
    kw_as,
    kw_true,
    kw_false,
    kw_const,
    kw_mod,
    kw_use,

    // Delimiters
    l_paren, // (
    r_paren, // )
    l_brace, // {
    r_brace, // }
    l_bracket, // [
    r_bracket, // ]

    // Punctuation & operators
    comma, // ,
    semi, // ;
    colon, // :
    colon_colon, // ::
    dot, // .
    dot_dot, // ..
    dot_dot_eq, // ..=
    arrow, // ->
    fat_arrow, // =>
    question, // ?
    hash, // #
    at, // @

    plus, // +
    plus_percent, // +%
    plus_pipe, // +|
    minus, // -
    minus_percent, // -%
    minus_pipe, // -|
    star, // *
    star_percent, // *%
    slash, // /
    percent, // %

    store,
    percent_eq,
    kw_copy,
    kw_instance,
    kw_suspend,
    kw_race,
    kw_parallel,
    kw_spawn,
    kw_wait,
    kw_join,
    kw_scope,
    kw_once,
    kw_alias,
    kw_not,
    kw_or,
    kw_and,
    eq, // =
    eq_eq, // ==
    bang, // !
    bang_eq, // !=
    lt, // <
    lt_eq, // <=
    gt, // >
    gt_eq, // >=
    shl, // <<
    shr, // >>

    plus_eq, // +=
    minus_eq, // -=
    star_eq, // *=
    slash_eq, // /=

    amp, // &
    amp_amp, // &&
    pipe, // |
    pipe_pipe, // ||
    caret, // ^
};

pub const Token = struct {
    kind: TokenKind,
    span: Span,
};

pub fn keywordLookup(text: []const u8) ?TokenKind {
    const map = std.StaticStringMap(TokenKind).initComptime(.{
        .{ "copy", .kw_copy },
        .{ "instance", .kw_instance },
        .{ "suspend", .kw_suspend },
        .{ "race", .kw_race },
        .{ "parallel", .kw_parallel },
        .{ "spawn", .kw_spawn },
        .{ "wait", .kw_wait },
        .{ "join", .kw_join },
        .{ "scope", .kw_scope },
        .{ "once", .kw_once },
        .{ "alias", .kw_alias },
        .{ "not", .kw_not },
        .{ "or", .kw_or },
        .{ "and", .kw_and },
        .{ "fn", .kw_fn },
        .{ "mut", .kw_mut },
        .{ "out", .kw_out },
        .{ "trait", .kw_trait },
        .{ "type", .kw_type },
        .{ "view", .kw_view },
        .{ "linear", .kw_linear },
        .{ "pinned", .kw_pinned },
        .{ "extern", .kw_extern },
        .{ "packed", .kw_packed },
        .{ "static", .kw_static },
        .{ "late", .kw_late },
        .{ "pub", .kw_pub },
        .{ "unsafe", .kw_unsafe },
        .{ "move", .kw_move },
        .{ "for", .kw_for },
        .{ "in", .kw_in },
        .{ "while", .kw_while },
        .{ "loop", .kw_loop },
        .{ "if", .kw_if },
        .{ "else", .kw_else },
        .{ "match", .kw_match },
        .{ "return", .kw_return },
        .{ "break", .kw_break },
        .{ "continue", .kw_continue },
        .{ "become", .kw_become },
        .{ "defer", .kw_defer },
        .{ "errdefer", .kw_errdefer },
        .{ "from", .kw_from },
        .{ "uses", .kw_uses },
        .{ "dyn", .kw_dyn },
        .{ "where", .kw_where },
        .{ "true", .kw_true },
        .{ "false", .kw_false },
        .{ "use", .kw_use },
    });
    return map.get(text);
}
