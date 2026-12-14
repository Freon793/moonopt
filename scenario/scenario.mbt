///|
/// Absolute replacements, addressed by exact row or variable name.
pub(all) enum Change {
  Cost(String, Double)
  Rhs(String, Double)
  Lower(String, Double)
  Upper(String, Double)
}

///|
/// Amount is in the original units. Index identifies even unnamed rows.
pub struct Violation {
  kind : String
  name : String
  index : Int32
  amount : Double
}

///|
/// A feasible plan has no violations and a value under the changed objective.
pub struct Review {
  violations : Array[Violation]
  repriced : Double?
}

///|
pub struct Comparison {
  solution : @moonopt.Solution
  /// Missing only when there was no baseline point to review.
  review : Review?
  /// Scenario optimum minus baseline optimum, in either direction.
  objective_delta : Double?
  /// Benefit of switching from a feasible repriced plan to a proven optimum.
  improvement : Double?
}

///|
pub struct Report {
  baseline : @moonopt.Solution
  plan : Array[Double]?
  plan_objective : Double?
  scenarios : Array[Comparison]
}

///|
/// Solve the baseline once and apply each group of changes independently.
/// Review the supplied feasible plan (in model order) or the baseline solution
/// at the new parameters. Each solve gets its own SolveOptions budgets.
pub fn analyze(
  model : @model.Model,
  scenarios : Array[Array[Change]],
  plan~ : Array[Double]? = None,
  options~ : @moonopt.SolveOptions = @moonopt.SolveOptions::default(),
) -> Result[Report, String] {
  let n = model.num_vars()
  if scenarios.length() < 1 || scenarios.length() > 64 {
    return Err("expected 1 to 64 scenarios")
  }
  if n < 1 || n > 1000 || model.num_constraints() > 2500 {
    return Err(
      "scenario models require 1 to 1000 variables and at most 2500 rows",
    )
  }
  let mut remaining = 100000
  for row in model.constraints {
    remaining -= row.terms.length()
    if remaining < 0 {
      return Err("scenario limit of 100000 row terms exceeded")
    }
  }
  let issues = model.validate()
  if !issues.is_empty() {
    return Err(issues[0])
  }
  let variables : Map[String, Int32] = Map([])
  let rows : Map[String, Int32] = Map([])
  for j, variable in model.vars {
    variables[variable.name] = j
  }
  for i, row in model.constraints {
    // Duplicate labels do not prevent changing an unrelated parameter.
    rows[row.name] = if rows.get(row.name) is Some(_) { -1 } else { i }
  }
  let models = []
  for i, changes in scenarios {
    match changed_model(model, changes, variables, rows) {
      Err(reason) => return Err("scenario \{i + 1}: \{reason}")
      Ok(m) => models.push(m)
    }
  }
  if plan is Some(point) && point.length() != n {
    return Err("expected one plan value per variable in model order")
  }
  let baseline = @moonopt.solve_with(model, options)
  if !finite_solution(baseline) {
    return Err("non-finite baseline solution")
  }
  let original = match plan {
    Some(point) => Some(point.copy())
    None =>
      if baseline.values.length() == n {
        Some(baseline.values.copy())
      } else {
        None
      }
  }
  let plan_objective = match original {
    None => None
    Some(point) =>
      match review_plan(model, point) {
        Err(reason) => return Err(reason)
        Ok({ repriced: Some(value), .. }) => Some(value)
        Ok(_) => return Err("plan is infeasible in the baseline model")
      }
  }
  let results = []
  for i, m in models {
    let solution = @moonopt.solve_with(m, options)
    if !finite_solution(solution) {
      return Err("scenario \{i + 1}: non-finite solution")
    }
    let review = match original {
      None => None
      Some(point) =>
        match review_plan(m, point) {
          Err(reason) => return Err("scenario \{i + 1}: \{reason}")
          Ok(check) => Some(check)
        }
    }
    let optimal = solution.status == @moonopt.SolveStatus::Optimal
    let delta = if optimal && baseline.status == @moonopt.SolveStatus::Optimal {
      Some(solution.objective - baseline.objective)
    } else {
      None
    }
    let improvement = match review {
      Some({ repriced: Some(value), .. }) if optimal => {
        let gain = if model.sense() == @model.Sense::Minimize {
          value - solution.objective
        } else {
          solution.objective - value
        }
        if @core.approx_negative(gain, abs=1.0e-9) {
          return Err("scenario \{i + 1}: feasible plan beats reported optimum")
        }
        Some(if @core.approx_zero(gain, abs=1.0e-9) { 0.0 } else { gain })
      }
      _ => None
    }
    for value in [delta, improvement] {
      if value is Some(v) && !@core.is_finite(v) {
        return Err("scenario \{i + 1}: non-finite comparison")
      }
    }
    results.push(Comparison::{
      solution,
      review,
      objective_delta: delta,
      improvement,
    })
  }
  Ok({ baseline, plan: original, plan_objective, scenarios: results, })
}

///|
fn finite_solution(solution : @moonopt.Solution) -> Bool {
  @core.is_finite(solution.objective) &&
  @core.is_finite(solution.bound) &&
  solution.values.iter().all(@core.is_finite)
}

///|
/// Model::clone shares row terms. Replace entire rows and never write into
/// those terms. Check the completed box so a simultaneous bound shift works
/// in either order.
fn changed_model(
  base : @model.Model,
  changes : Array[Change],
  variables : Map[String, Int32],
  rows : Map[String, Int32],
) -> Result[@model.Model, String] {
  if changes.is_empty() || changes.length() > 128 {
    return Err("expected 1 to 128 changes")
  }
  let costs : Map[Int32, Double] = Map([])
  let rhs : Map[Int32, Double] = Map([])
  let lower : Map[Int32, Double] = Map([])
  let upper : Map[Int32, Double] = Map([])
  for change in changes {
    let (name, value, lookup, target) = match change {
      Cost(name, v) => (name, v, variables, costs)
      Rhs(name, v) => (name, v, rows, rhs)
      Lower(name, v) => (name, v, variables, lower)
      Upper(name, v) => (name, v, variables, upper)
    }
    if name.trim().is_empty() ||
      !@core.is_finite(value) ||
      @core.fabs(value) >= @model.infinite_bound {
      return Err("expected a name and a finite value with magnitude below 1e30")
    }
    let index = match lookup.get(name) {
      None => return Err("unknown name '\{name}'")
      Some(-1) => return Err("ambiguous row '\{name}'")
      Some(index) => index
    }
    if target.get(index) is Some(_) {
      return Err("duplicate change for '\{name}'")
    }
    target[index] = value
  }
  let out = base.clone()
  if !costs.is_empty() {
    let obj : Array[(Int32, Double)] = []
    for (j, coefficient) in base.objective() {
      if costs.get(j) is None {
        obj.push((j, coefficient))
      }
    }
    for j, coefficient in costs {
      obj.push((j, coefficient))
    }
    out.set_objective(obj)
  }
  for j, v in base.vars {
    if lower.get(j) is None && upper.get(j) is None {
      continue
    }
    let lb = lower.get(j).unwrap_or(v.lb)
    let ub = upper.get(j).unwrap_or(v.ub)
    if lb > ub {
      return Err("lower bound exceeds upper bound for '\{v.name}'")
    }
    out.set_var_bounds(j, lb, ub)
  }
  if !rhs.is_empty() {
    out.constraints.clear()
    for i, row in base.constraints {
      match rhs.get(i) {
        None => out.constraints.push(row)
        Some(b) => out.add_named_constraint(row.terms, row.rel, b, row.name)
      }
    }
  }
  Ok(out)
}

///|
/// Check in original units with scaled residuals. A missing plan or an
/// infeasible old plan must never turn into a zero-cost alternative.
fn review_plan(
  model : @model.Model,
  point : Array[Double],
) -> Result[Review, String] {
  let violations : Array[Violation] = []
  for j, value in point {
    if !@core.is_finite(value) {
      return Err("non-finite plan value")
    }
    let v = model.get_var(j)
    let tolerance = 1.0e-7 * (1.0 + @core.fabs(value))
    for entry in [("lower", v.lb - value), ("upper", value - v.ub)] {
      let (kind, amount) = entry
      if amount > tolerance {
        violations.push({ kind, name: v.name, index: j, amount, })
      }
    }
    let fraction = @core.fabs(value - value.round())
    if v.is_int && fraction > 1.0e-7 {
      violations.push({
        kind: "integer",
        name: v.name,
        index: j,
        amount: fraction,
      })
    }
  }
  for i, row in model.constraints {
    let sum = @core.CompensatedSum::new()
    let scale = @core.CompensatedSum::new()
    scale.add(1.0 + @core.fabs(row.rhs))
    for (j, coef) in row.terms {
      let term = point[j] * coef
      sum.add(term)
      scale.add(@core.fabs(term))
    }
    let residual = sum.value() - row.rhs
    if !@core.is_finite(residual) || !@core.is_finite(scale.value()) {
      return Err("non-finite activity for row \{i}")
    }
    let amount = match row.rel {
      LessEqual => residual
      GreaterEqual => -residual
      Equal => @core.fabs(residual)
    }
    if amount > 1.0e-7 * scale.value() {
      violations.push({ kind: "row", name: row.name, index: i, amount, })
    }
  }
  if !violations.is_empty() {
    return Ok({ violations, repriced: None, })
  }
  let value = @presolve.objective_value(model, point)
  if !@core.is_finite(value) {
    return Err("non-finite plan objective")
  }
  Ok({ violations, repriced: Some(value), })
}
