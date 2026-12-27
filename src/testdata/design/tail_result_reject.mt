-- rejects borrow_conflict
struct D { a:u32,b:u32 }
pub fn get(p:&D)->&u32 { &p.a }
pub fn via(p:&D)->&u32 { become get(p) }
fn main()->u32 { mut x=D(a:1,b:2); r=via(&x); x.a:=9; *r }
