-- rejects borrow_conflict
static mut N:u32 = 1
pub get()->&u32 { &N }
main()->u32 { r=get(); N:=2; *r }
