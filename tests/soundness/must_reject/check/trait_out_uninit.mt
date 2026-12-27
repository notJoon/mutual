trait Fill { fn fill(&self, dst: &out u32) }
instance Fill for u32 { fn fill(&self, dst: &out u32) {} }
