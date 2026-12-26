-- returns 1
static mut N:u32 = 1
pub get()->&u32 { &N }
main()->u32 { r=get(); n=*r; N:=2; n }
