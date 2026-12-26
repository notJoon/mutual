-- accepts
pub type H(a:u32)
pub type R(n:u32,h:H)
pub type D(pub r:R,other:u32)
extern fn header(d:&D)->&H from d.r
fn text(h:&H)->&u32 { &h.a }
pub fn title(d:&D)->&u32 from d.r { text(unsafe { header(d) }) }
fn f(d:&mut D)->u32 { t=title(&*d); d.other:=7; *t }
