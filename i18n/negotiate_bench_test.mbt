///|
/// Time one public negotiation, not catalog construction or request dispatch.
/// Compare the same exact and parent hits as unrelated locales are added.
test "negotiate catalog hits" (it : @bench.T) {
  for size in [2, 256] {
    let entries : Array[(String, Array[(String, String)])] = [("en", [])]
    for i in 0..<(size - 2) {
      entries.push(("x-\{i}", []))
    }
    entries.push(("fr-CA", []))
    let catalog = Catalog::new(default="en", locales=entries)
    it.bench(name="exact, \{size} locales", () => {
      it.keep(catalog.negotiate("fr-CA, en;q=0.8"))
    })
    it.bench(name="parent, \{size} locales", () => {
      it.keep(catalog.negotiate("fr-CA-x-shop, en;q=0.8"))
    })
  }
}
