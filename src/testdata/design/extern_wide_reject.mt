-- rejects borrow_conflict
struct H { a:u32 }
struct D { n:u32,h:H }
extern fn header(d:&D)->&H from d
fn text(h:&H)->&u32 { &h.a }
pub fn title(d:&D)->&u32 { text(unsafe { header(d) }) }
fn f(d:&mut D)->u32 { t=title(&*d); d.h.a:=7; *t }
