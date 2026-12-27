-- rejects borrow_conflict
struct D { a:u32 }
pub fn get(d:&D)->&u32 { &d.a }
pub fn pick(p:& &D)->&u32 { get(*p) }
fn main()->u32 { mut x=D(a:1); d=&x; r=pick(&d); x.a:=7; *r }
