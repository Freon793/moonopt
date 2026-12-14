///|
/// Library counterpart of the transport.lp command in the README.
fn main {
  let m = @model.Model::new(Minimize)
  let a = m.add_var("a")
  let b = m.add_var("b")
  let c = m.add_var("c")
  let d = m.add_var("d")
  m.set_objective([(a, 2.0), (b, 3.0), (c, 1.0), (d, 4.0)])
  m.add_named_constraint([(a, 1.0), (b, 1.0)], Equal, 3.0, "plant_1")
  m.add_named_constraint([(c, 1.0), (d, 1.0)], Equal, 2.0, "plant_2")
  m.add_named_constraint([(a, 1.0), (c, 1.0)], Equal, 2.0, "customer_1")
  m.add_named_constraint([(b, 1.0), (d, 1.0)], Equal, 3.0, "customer_2")
  let report = match @scenario.analyze(m, [[Cost("b", 6.0)]]) {
    Err(reason) => {
      println(reason)
      return
    }
    Ok(r) => r
  }
  let change = report.scenarios[0]
  guard change.review is Some({ repriced: Some(cost), .. }) &&
    change.improvement is Some(saved) &&
    change.objective_delta is Some(delta) else {
    println("No proven comparison available")
    return
  }
  println(
    "baseline=\{report.baseline.objective} repriced=\{cost} optimized=\{change.solution.objective}",
  )
  println("objective_delta=\{delta} improvement=\{saved}")
}
