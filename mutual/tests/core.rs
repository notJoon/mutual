use infer::{hir::ExprKind, InferredType, IntTy};
use mutual::check;

#[test]
fn literal_type_by_expression_id() {
    let program = check("fn f() -> u16 { 42 }").unwrap();
    let ExprKind::Block(_, Some(tail)) = &program.module().functions[0].body.kind else {
        panic!("expected a tail")
    };
    assert_eq!(
        program.type_at(tail.id),
        Some(&InferredType::Integer(IntTy::U16))
    );
    assert_eq!(program.literal(tail.id).unwrap().value(), 42);
}
