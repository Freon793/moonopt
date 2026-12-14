///|
let usage = "moon run cmd/scenario -- MODEL.lp|MODEL.mps [--plan v1,v2,...] [--max-nodes N] (--cost|--rhs|--lb|--ub) NAME VALUE ... [--next ...] [--json]"

///|
priv struct Request {
  cases : Array[Array[@analysis.Change]]
  plan : Array[Double]?
  options : @moonopt.SolveOptions
}

///|
fn arguments(args : Array[String]) -> Result[Request, String] {
  let cases : Array[Array[@analysis.Change]] = [[]]
  let mut plan = None
  let mut nodes = None
  let mut i = 2
  while i < args.length() {
    let flag = args[i]
    match flag {
      "--next" => {
        if cases[cases.length() - 1].is_empty() {
          return Err("empty scenario")
        }
        cases.push([])
        i += 1
      }
      "--json" => i += 1
      "--plan" => {
        if plan is Some(_) || i + 1 >= args.length() {
          return Err("expected one --plan v1,v2,...")
        }
        let point = []
        for item in args[i + 1].split(",") {
          match @format.parse_number(item.trim().to_owned()) {
            Some(v) => point.push(v)
            None => return Err("invalid plan value")
          }
        }
        plan = Some(point)
        i += 2
      }
      "--max-nodes" => {
        if nodes is Some(_) || i + 1 >= args.length() {
          return Err("expected one --max-nodes N")
        }
        match @format.parse_index(args[i + 1]) {
          Some(n) if n > 0 => nodes = Some(n)
          _ => return Err("expected a positive node budget")
        }
        i += 2
      }
      "--cost" | "--rhs" | "--lb" | "--ub" => {
        if i + 2 >= args.length() {
          return Err("expected \{flag} NAME VALUE")
        }
        let name = args[i + 1]
        let v = match @format.parse_number(args[i + 2]) {
          Some(v) => v
          None => return Err("invalid number for \{flag} \{name}")
        }
        cases[cases.length() - 1].push(
          match flag {
            "--cost" => Cost(name, v)
            "--rhs" => Rhs(name, v)
            "--lb" => Lower(name, v)
            _ => Upper(name, v)
          },
        )
        i += 3
      }
      _ => return Err("unknown flag '\{flag}'")
    }
  }
  if cases[cases.length() - 1].is_empty() {
    return Err("expected changes for each scenario")
  }
  let options = match nodes {
    None => @moonopt.SolveOptions::default()
    Some(n) => @moonopt.SolveOptions::with_max_nodes(n)
  }
  Ok({ cases, plan, options, })
}

///|
fn solve_json(s : @moonopt.Solution) -> Json {
  let status = match s.status {
    Optimal => "optimal"
    Infeasible => "infeasible"
    Unbounded => "unbounded"
    NodeLimit => "node-limit"
    NotSolved => "not-solved"
  }
  let has_bound = s.status is (Optimal | NodeLimit)
  {
    "status": status |> @json.to_json,
    "values": s.values |> @json.to_json,
    "objective": if s.values.is_empty() {
      Json::null()
    } else {
      s.objective |> @json.to_json
    },
    "bound": if has_bound {
      s.bound |> @json.to_json
    } else {
      Json::null()
    },
    "nodes": s.nodes |> @json.to_json,
    "message": s.message |> @json.to_json,
  }
}

///|
fn change_json(change : @analysis.Change) -> Json {
  let (field, name, value) = match change {
    Cost(name, v) => ("cost", name, v)
    Rhs(name, v) => ("rhs", name, v)
    Lower(name, v) => ("lb", name, v)
    Upper(name, v) => ("ub", name, v)
  }
  {
    "field": field |> @json.to_json,
    "name": name |> @json.to_json,
    "value": value |> @json.to_json,
  }
}

///|
// The default Option codec wraps Some in a one-element array. The CLI
// represents missing values as null and present values directly.
fn optional_number(value : Double?) -> Json {
  match value {
    Some(v) => Json::number(v)
    None => Json::null()
  }
}

///|
fn review_json(review : @analysis.Review) -> Json {
  let violations : Array[Json] = []
  for v in review.violations {
    violations.push({
      "kind": v.kind |> @json.to_json,
      "name": v.name |> @json.to_json,
      "index": v.index |> @json.to_json,
      "amount": v.amount |> @json.to_json,
    })
  }
  {
    "feasible": review.violations.is_empty() |> @json.to_json,
    "violations": violations |> @json.to_json,
    "repriced": optional_number(review.repriced),
  }
}

///|
fn run(args : Array[String], text : String) -> Result[Json, String] {
  let req = match arguments(args) {
    Err(e) => return Err(e)
    Ok(req) => req
  }
  let parsed = if args[1].to_lower().has_suffix(".lp") {
    @format.read_lp(text)
  } else {
    @format.parse_mps(text)
  }
  let model = match parsed {
    Ok(model) => model
    Err(issue) => return Err(issue.to_text())
  }
  let report = match
    @analysis.analyze(model, req.cases, plan=req.plan, options=req.options) {
    Ok(r) => r
    Err(e) => return Err(e)
  }
  let cases : Array[Json] = []
  for i, item in report.scenarios {
    cases.push({
      "changes": req.cases[i].map(change_json) |> @json.to_json,
      "solution": solve_json(item.solution),
      "review": item.review.map(review_json).unwrap_or(Json::null()),
      "objective_delta": optional_number(item.objective_delta),
      "improvement": optional_number(item.improvement),
    })
  }
  Ok({
    "sense": Json::string(if model.sense() is Maximize { "max" } else { "min" }),
    "variables": model.vars.map(v => v.name) |> @json.to_json,
    "baseline": solve_json(report.baseline),
    "plan": report.plan.map(v => @json.to_json(v)).unwrap_or(Json::null()),
    "plan_objective": optional_number(report.plan_objective),
    "scenarios": cases |> @json.to_json,
  })
}

///|
fn main {
  let args = @env.args()
  if args.length() == 2 && args[1] == "--help" {
    println(usage)
    return
  }
  let result = if args.length() < 3 {
    Err(usage)
  } else {
    try @fs.read_file_to_string(args[1]) catch {
      @fs.IOError(message) => Err(message)
    } noraise {
      text => run(args, text)
    }
  }
  match result {
    Ok(report) => println(report.stringify())
    Err(message) => {
      let error : Json = { "error": message |> @json.to_json }
      println(error.stringify())
      @sys.exit(2)
    }
  }
}
