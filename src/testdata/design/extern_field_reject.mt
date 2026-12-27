-- rejects borrow_conflict
struct H { a:u32 }
struct R { n:u32,h:H }
struct D { r:R }
extern fn header(d:&D)->&H from d.r
fn text(h:&H)->&u32 { &h.a }
pub fn title(d:&D)->&u32 { text(unsafe { header(d) }) }
fn f(d:&mut D)->u32 { t=title(&*d); d.r.h.a:=7; *t }
