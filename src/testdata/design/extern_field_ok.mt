-- accepts
type H(a:u32)
type R(n:u32,h:H)
type D(r:R,other:u32)
extern header(d:&D)->&H from d.r
text(h:&H)->&u32 { &h.a }
pub title(d:&D)->&u32 { text(unsafe { header(d) }) }
f(d:&mut D)->u32 { t=title(&*d); d.other:=7; *t }
