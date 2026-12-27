trait Val { fn val(self) -> Self }
instance Val for u64 { fn val(self) -> Self = self }
fn main() -> u64 { x = 42; x.val() }
