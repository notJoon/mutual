-- returns 3
static mut N:u32 = 1
pub get()->&mut u32 { &mut N }
main()->u32 { r=get(); *r:=3; N }
