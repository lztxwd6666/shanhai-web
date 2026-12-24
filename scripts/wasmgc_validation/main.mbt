///|
fn main {
  let bounds = @validation.JsonStringLength::new(min=2, max=3) catch {
    _ => abort("invalid constant string bounds")
  }
  let contract = @validation.JsonObjectContract::new(
    [{ name: "display", kind: String, required: true, }],
    lengths=Map([("display", bounds)]),
  ) catch {
    _ => abort("invalid constant display-name contract")
  }
  for payload in @env.args()[1:] {
    let body = @json.parse(payload) catch {
      _ => {
        println("{\"parse_error\":true}")
        continue
      }
    }
    println(@validation.errors_to_json(contract.validate(body)).stringify())
  }
}
