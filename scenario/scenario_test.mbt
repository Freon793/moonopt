///|
fn production() -> @model.Model {
  let m = @model.Model::new(Maximize)
  let x = m.add_var("x")
  let y = m.add_var("y")
  m.set_objective([(x, 5.0), (y, 4.0)])
  m.add_named_constraint([(x, 6.0), (y, 4.0)], LessEqual, 24.0, "machine")
  m.add_named_constraint([(x, 1.0), (y, 2.0)], LessEqual, 6.0, "labour")
  m
}

///|
fn near(actual : Double?, expected : Double) -> Unit raise {
  guard actual is Some(v) else { fail("missing number") }
  assert_true(@core.approx_eq(v, expected, abs=1.0e-7))
}

///|
test "a capacity cut reports the missing hours, not savings on an infeasible plan" {
  guard @scenario.analyze(production(), [[Rhs("machine", 18.0)]]) is Ok(report) else {
    fail("capacity")
  }
  let change = report.scenarios[0]
  near(Some(report.baseline.objective), 21.0)
  near(Some(change.solution.objective), 16.5)
  near(change.objective_delta, -4.5)
  guard change.review is Some(review) else { fail("plan") }
  assert_true(review.repriced is None)
  assert_true(change.improvement is None)
  assert_eq(review.violations.length(), 1)
  assert_eq(review.violations[0].name, "machine")
  near(Some(review.violations[0].amount), 6.0)
}

///|
test "custom plan is repriced under the changed maximisation objective" {
  let changes : Array[Array[@scenario.Change]] = [[Cost("x", 0.0)]]
  guard @scenario.analyze(production(), changes, plan=Some([2.0, 1.0]))
    is Ok(report) else {
    fail("plan")
  }
  let changed = report.scenarios[0]
  guard changed.review is Some(review) else { fail("review") }
  near(review.repriced, 4.0)
  near(report.plan_objective, 14.0)
  near(changed.improvement, 8.0)
  near(changed.objective_delta, -9.0)
  assert_true(
    @scenario.analyze(production(), changes, plan=Some([4.0, 1.0])) is Err(_),
  )
  assert_true(
    @scenario.analyze(production(), changes, plan=Some([1.0])) is Err(_),
  )
}

///|
test "a small but real saving on a large fixed cost survives comparison" {
  let m = @model.Model::new(Minimize)
  let fixed = m.add_var("fixed", lb=1.0, ub=1.0)
  let x = m.add_var("x", ub=1.0)
  m.set_objective([(fixed, 1.0e10), (x, 2.0)])
  guard @scenario.analyze(m, [[Cost("x", 1.0)]], plan=Some([1.0, 1.0])) is Ok(r) else {
    fail("large fixed cost")
  }
  near(r.scenarios[0].improvement, 1.0)
}

///|
test "integer coverage and lower and upper bounds keep their units" {
  let m = @model.Model::new(Minimize)
  let a = m.add_var("a", is_int=true)
  let b = m.add_var("b", is_int=true)
  m.set_objective([(a, 6.0), (b, 5.0)])
  m.add_named_constraint([(a, 4.0), (b, 2.0)], GreaterEqual, 5.0, "demand")
  guard @scenario.analyze(m, [
      [Rhs("demand", 7.0)],
      [Upper("a", 0.0), Lower("b", 3.0)],
    ])
    is Ok(report) else {
    fail("shift")
  }
  near(Some(report.baseline.objective), 11.0)
  near(report.scenarios[0].objective_delta, 1.0)
  near(report.scenarios[1].objective_delta, 4.0)
  guard report.scenarios[0].review is Some(r) else { fail("row") }
  near(Some(r.violations[0].amount), 1.0)
  guard report.scenarios[1].review is Some(bx) else { fail("box") }
  assert_eq(bx.violations.length(), 2)
  assert_eq(bx.violations[0].kind, "upper")
  assert_eq(bx.violations[1].kind, "lower")
  assert_true(
    @scenario.analyze(m, [[Cost("a", 3.0)]], plan=Some([1.5, 0.0])) is Err(_),
  )
}

///|
test "no scenario inherits earlier changes or mutates the caller's model" {
  let m = production()
  let a : Array[@scenario.Change] = [Rhs("machine", 18.0), Cost("x", 7.0)]
  let b : Array[@scenario.Change] = [Upper("x", 2.0)]
  guard @scenario.analyze(m, [a, b]) is Ok(ab) else { fail("ab") }
  guard @scenario.analyze(m, [b, a]) is Ok(ba) else { fail("ba") }
  for i in 0..<2 {
    near(
      ab.scenarios[i].objective_delta,
      ba.scenarios[1 - i].objective_delta.unwrap(),
    )
  }
  near(Some(m.constraint(0).rhs), 24.0)
  near(Some(m.objective()[0].1), 5.0)
  near(Some(m.get_var(0).ub), @model.infinite_bound)
  near(Some(@moonopt.solve(m).objective), 21.0)
}

///|
test "changed LPs agree with independent dense tableau over a parameter grid" {
  let m = production()
  for cap in [8.0, 13.0, 18.0, 24.0, 40.0] {
    for price in [0.0, 2.0, 5.0, 9.0] {
      let dense = @oracle.solve_standard(2, [price, 4.0], [
        ([6.0, 4.0], LessEqual, cap),
        ([1.0, 2.0], LessEqual, 6.0),
      ])
      assert_eq(dense.status, @oracle.OracleStatus::Optimal)
      guard @scenario.analyze(m, [[Rhs("machine", cap), Cost("x", price)]])
        is Ok(r) else {
        fail("grid")
      }
      let sol = r.scenarios[0].solution
      assert_eq(sol.status, @moonopt.SolveStatus::Optimal)
      near(Some(sol.objective), dense.objective)
    }
  }
}

///|
test "reject invalid, ambiguous and duplicate inputs before returning a batch" {
  let m = production()
  assert_true(@scenario.analyze(m, []) is Err(_))
  assert_true(@scenario.analyze(m, [[]]) is Err(_))
  assert_true(
    @scenario.analyze(m, [[Cost("x", 2.0)], [Rhs("unknown", 2.0)]]) is Err(_),
  )
  assert_true(
    @scenario.analyze(m, [[Cost("x", 2.0), Cost("x", 3.0)]]) is Err(_),
  )
  assert_true(
    @scenario.analyze(m, [[Lower("y", 3.0), Upper("y", 1.0)]]) is Err(_),
  )
  assert_true(@scenario.analyze(m, [[Rhs("machine", 1.0e30)]]) is Err(_))
  assert_true(@scenario.analyze(m, Array::make(65, [Cost("x", 1.0)])) is Err(_))
  m.add_named_constraint([(0, 1.0)], LessEqual, 2.0, "machine")
  assert_true(@scenario.analyze(m, [[Rhs("machine", 1.0)]]) is Err(_))
}

///|
test "infeasible scenario and missing baseline have no optimum difference" {
  let m = production()
  guard @scenario.analyze(m, [[Rhs("machine", -1.0)]]) is Ok(r) else {
    fail("rhs")
  }
  assert_eq(r.scenarios[0].solution.status, @moonopt.SolveStatus::Infeasible)
  assert_true(r.scenarios[0].objective_delta is None)
  m.set_var_bounds(0, 6.0, 10.0)
  guard @scenario.analyze(m, [[Lower("x", 0.0)]]) is Ok(repaired) else {
    fail("bound")
  }
  assert_eq(repaired.baseline.status, @moonopt.SolveStatus::Infeasible)
  assert_eq(
    repaired.scenarios[0].solution.status,
    @moonopt.SolveStatus::Optimal,
  )
  assert_true(repaired.scenarios[0].review is None)
  assert_true(repaired.scenarios[0].improvement is None)
  assert_true(repaired.scenarios[0].objective_delta is None)
}

///|
test "a limited search keeps its bound without claiming an optimal improvement" {
  let m = @model.Model::new(Maximize)
  let x = m.add_var("x", ub=2.0, is_int=true)
  let y = m.add_var("y", ub=2.0, is_int=true)
  m.set_objective([(x, 5.0), (y, 4.0)])
  m.add_named_constraint([(x, 6.0), (y, 4.0)], LessEqual, 12.0, "cap")
  let options : @moonopt.SolveOptions = {
    max_nodes: 1,
    max_iterations: 10000,
    presolve: true,
    cut_rounds: 0,
  }
  guard @scenario.analyze(m, [[Rhs("cap", 13.0)]], options~) is Ok(r) else {
    fail("limit")
  }
  let c = r.scenarios[0]
  assert_eq(c.solution.status, @moonopt.SolveStatus::NodeLimit)
  near(Some(c.solution.bound), 73.0 / 6.0)
  assert_true(c.improvement is None)
  assert_true(c.objective_delta is None)
}
