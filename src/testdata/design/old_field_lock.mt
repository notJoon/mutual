-- accepts
type D(a:u32,b:u32)
pub get(d:&D)->&u32 { &d.a }
