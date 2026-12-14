# 一份模型，多个参数情景

在仓库根目录运行，首次使用先执行 `moon update`。以下示例使用仓库源码。Mooncakes 上的 `0.6.0` 尚未包含此功能。

## 改变运价，比较沿用原路线和重新调运

[transport.lp](transport.lp) 有两家工厂、两个客户和四条运输线路。基准模型中，线路 `b` 的单价为 3。

```bash
moon run cmd/scenario -- examples/scenarios/transport.lp --cost b 6
```

JSON 中的 `variables` 给出变量顺序 `[a,b,c,d]`。基准最优路线为 `[0,3,2,0]`，费用 11。将线路 `b` 的单价改为 6 后，检查 `scenarios[0]` 中的字段。

| 字段 | 预期值 | 含义 |
| --- | --- | --- |
| `review.feasible` | `true` | 原路线仍满足全部供需约束 |
| `review.repriced` | 20 | 仍走原路线，按新单价计算 |
| `solution.values` | `[2,1,0,2]` | 调整后的运输量 |
| `solution.objective` | 18 | 调整后的最低费用 |
| `objective_delta` | 7 | 两次最优费用之差，18 − 11 |
| `improvement` | 2 | 在同一新运价下改线节省的费用，20 − 18 |

将命令最后的 `6` 换成 `4`，原路线仍最优，调整收益为 0。也可以输入实际在用的方案，一次比较两种新运价。

```bash
moon run cmd/scenario -- examples/scenarios/transport.lp --plan "1,2,1,1" --cost b 4 --next --cost b 6
```

`--plan` 按基准模型变量顺序给出完整向量，程序先在基准模型上检查其可行性。省略时默认使用求解器找到的基准方案。每个 `--next` 都从同一份基准模型重新开始。一个情景内可同时使用 `--cost`、`--rhs`、`--lb`、`--ub`。改动值为替换值。模型名称区分大小写。

## 当原方案不再可行

```bash
moon run cmd/scenario -- examples/scenarios/production.lp --rhs machine_hours 18
moon run cmd/scenario -- examples/scenarios/shift.lp --rhs demand 7
```

| 输入 | 变化 | `review.violations` | 新解 | 目标变化 |
| --- | --- | --- | --- | --- |
| [生产](production.lp) | 可用机器工时 24 → 18 | `machine_hours` 超出 6 | `[1.5,2.25]` | 最大利润 21 → 16.5 |
| [排班](shift.lp) | 最低需求 5 → 7 | `demand` 缺 1 | `[2,0]` | 最低费用 11 → 12 |

两例中原方案均不可行，`review.repriced` 和 `improvement` 为 `null`。浮点输出保留原始精度，核对上表时可用绝对容差 `1e-7`。

## 从程序调用

```bash
moon run examples/scenarios
moon test scenario cmd/scenario --deny-warn
```

[完整的 MoonBit 示例](main.mbt) 直接构建运输模型并调用 `@scenario.analyze(m, [[Cost("b", 6.0)]])`。
[库接口与限制](../../docs/api.md#scenario) · [库测试](../../scenario/scenario_test.mbt) · [CLI 测试](../../cmd/scenario/main_wbtest.mbt)
