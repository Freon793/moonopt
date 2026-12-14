///|
test "freight increase compares the same plan at new rates before rerouting" {
  let text = "Minimize\n obj: 2 a + 3 b + c + 4 d\nSubject To\n plant_1: a + b = 3\n plant_2: c + d = 2\n customer_1: a + c = 2\n customer_2: b + d = 3\nEnd\n"
  let args = [
    "scenario", "transport.lp", "--cost", "b", "6", "--next", "--rhs", "plant_1",
    "2", "--json",
  ]
  guard run(args, text) is Ok(report) else { fail("parse or compare") }
  guard report is { "scenarios": [price, shortage], .. } else {
    fail("missing scenarios")
  }
  assert_true(
    price
    is {
      "review": { "feasible": true, "repriced": 20, .. },
      "improvement": 2,
      "objective_delta": 7,
      ..
    },
  )
  assert_true(
    shortage
    is {
      "review": { "feasible": false, "repriced": Null, .. },
      "improvement": Null,
      "objective_delta": Null,
      ..
    },
  )
}

///|
test "MPS input, supplied plan, simultaneous bounds, and changed objective" {
  let text = "NAME PROD\nOBJSENSE\n MAX\nROWS\n N COST\n L CAP\nCOLUMNS\n X COST 2 CAP 1\nRHS\n RHS CAP 3\nENDATA\n"
  let args = [
    "scenario", "model.mps", "--plan", "1", "--cost", "X", "3", "--lb", "X", "1",
    "--ub", "X", "2",
  ]
  guard run(args, text) is Ok(report) else { fail("MPS") }
  assert_true(
    report
    is {
      "plan": [1],
      "scenarios": [{ "improvement": 3, "review": { "repriced": 3, .. }, .. }],
      ..
    },
  )
}

///|
test "malformed flags, bad budgets and empty scenarios return errors" {
  for
    args in [
      ["cmd", "a.lp", "--rhs", "x"],
      ["cmd", "a.lp", "--lb", "x", "oops"],
      ["cmd", "a.lp", "--next"],
      ["cmd", "a.lp", "--ub", "x", "1", "--next"],
      ["cmd", "a.lp", "--max-nodes", "0", "--lb", "x", "0"],
      ["cmd", "a.lp", "--bad", "x", "1"],
      ["cmd", "a.lp", "--plan", "1,x"],
    ] {
    assert_true(arguments(args) is Err(_))
  }
}
