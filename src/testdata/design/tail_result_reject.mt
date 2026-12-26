-- rejects borrow_conflict
type D(a:u32,b:u32)
pub get(p:&D)->&u32 { &p.a }
pub via(p:&D)->&u32 { become get(p) }
main()->u32 { mut x=D(a:1,b:2); r=via(&x); x.a:=9; *r }
