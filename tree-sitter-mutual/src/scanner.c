#include "tree_sitter/parser.h"

enum TokenType { END_BITWISE_AND };

void *tree_sitter_mutual_external_scanner_create(void) { return NULL; }
void tree_sitter_mutual_external_scanner_destroy(void *payload) {}
unsigned tree_sitter_mutual_external_scanner_serialize(void *payload, char *buffer) { return 0; }
void tree_sitter_mutual_external_scanner_deserialize(void *payload, const char *buffer, unsigned length) {}

bool tree_sitter_mutual_external_scanner_scan(void *payload, TSLexer *lexer, const bool *valid_symbols) {
    // Adjacent ampersands form a single logical operator in infix position.
    if (!valid_symbols[END_BITWISE_AND] || lexer->lookahead == '&') return false;
    lexer->result_symbol = END_BITWISE_AND;
    return true;
}
