-- rejects borrow_conflict
type D(a:u32)
pub get(d:&D)->&u32 { &d.a }
pub pick(p:& &D)->&u32 { get(*p) }
main()->u32 { mut x=D(a:1); d=&x; r=pick(&d); x.a:=7; *r }
