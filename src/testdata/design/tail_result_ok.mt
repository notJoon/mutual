-- accepts
struct D { a:u32,b:u32 }
fn get(p:&D)->&u32 { &p.a }
fn via(p:&D)->&u32 { become get(p) }
fn main()->u32 { mut x=D(a:1,b:2); r=via(&x); x.b:=9; *r }
