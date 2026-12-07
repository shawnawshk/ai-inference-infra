# 上线一个新模型

下面是在已经跑着 `ai-gateway` 的 Region 里加一个新模型的完整步骤。每个模型就是一个 values 文件加一次 `helm upgrade -i`，不会影响已经在跑的模型。

以 **Qwen/Qwen3-8B，用 vLLM，跑在 1 张 L40S 上**为例。

## 1. 定下这几件事

| 要定的 | 怎么定 |
|---|---|
| 模型名 | 调用方在请求里写的 `"model"`，比如 `qwen3-8b`。小写字母、数字和连字符。**每个 Region 都用同一个名字**，调用方切 Region 时才不用改请求 |
| 推理引擎 | SGLang、vLLM 或 TensorRT-LLM，见第 2 步 |
| 需要几张、什么样的 GPU | 见第 3 步 |
| 副本数 | 每个副本占一组 GPU。先从 1 开始 |

## 2. 选引擎镜像

用 Dynamo 1.7.0 官方的 runtime 镜像（`nvcr.io/nvidia/ai-dynamo/`），里面的引擎版本是固定的：

| 镜像 | 引擎版本 | 启动命令 | 指定模型的参数 | 设置模型名的参数（`modelNameArg`） |
|---|---|---|---|---|
| `sglang-runtime:1.7.0` | SGLang 0.5.23 | `python3 -m dynamo.sglang` | `--model-path <HF 模型 ID>` | `--served-model-name` |
| `vllm-runtime:1.7.0` | vLLM 0.33.0 | `python3 -m dynamo.vllm` | `--model <HF 模型 ID>` | `--served-model-name` |
| `tensorrtllm-runtime:1.7.0` | TensorRT-LLM 1.4.0rc2 | `python3 -m dynamo.trtllm` | 按 Dynamo 文档 | 按 Dynamo 文档 |

先确认这个引擎版本支持你的模型（看引擎的 release notes 或支持的模型列表）。引擎自己的参数（并行度、上下文长度、显存比例等）直接写进 `args`，Dynamo 会原样传给引擎。

**需要的引擎版本官方镜像里没有**的话，按顺序考虑：
1. 换一个更新的 Dynamo 版本，它会带更新的引擎。Dynamo platform（`infra/platform`）、Frontend（`charts/ai-gateway`）和 worker 镜像要用同一个 Dynamo 版本，一起升级、一起测
2. 用 Dynamo 源码里的工具（`container/render.py`）换一个引擎版本自己构建镜像，推到自己的 ECR。离 Dynamo 指定的版本越远越容易出问题，一定要先测

## 3. 选 GPU 和节点池

先估算显存：**BF16 权重大约是参数量 × 2 字节**，再留出 KV cache 的空间（上下文越长、并发越高，要的越多）。Qwen3-8B 的权重大约 16 GB，放在一张 48 GB 的 L40S 上，剩下的给 KV cache 就比较宽裕。

| 节点池 | 实例族 | 每张 GPU | 每台最多 |
|---|---|---|---|
| `gpu-small-spot` | g6 | L4，24 GB | 8 张（g6.48xlarge） |
| | g6e | L40S，48 GB | 8 张（g6e.48xlarge） |
| | g5 | A10G，24 GB | 8 张（g5.48xlarge） |
| `gpu-large-spot` | p5 | H100，80 GB | 8 张 |
| | p5e / p5en | H200，141 GB | 8 张 |
| | p6-b300 | B300，288 GB | 8 张 |
| `gpu-cb`（有 Capacity Block 时） | 同 `gpu-large-spot` | | |

- 一个副本要几张卡，就在 `resources.limits` 里写 `nvidia.com/gpu: <N>`，同时把引擎的张量并行设成 N（vLLM：`--tensor-parallel-size N`；SGLang：`--tp N`）。节点池会挑一台至少有 N 张卡的实例
- 想固定实例类型，在 `nodeSelector` 里加 `node.kubernetes.io/instance-type`，比如 `g6e.xlarge`。这个类型必须在所选节点池的实例族里，否则 pod 会一直 Pending
- 不是每个 Region 都有所有实例族。查某个 Region 有没有：`aws ec2 describe-instance-type-offerings --region <region> --location-type availability-zone --filters Name=instance-type,Values=g6e.xlarge`
- Spot 配额（Service Quotas 里的 `All G and VT Spot Instance Requests` / `All P Spot Instance Requests`）按 vCPU 算，要够这个模型所有副本用

## 4. 写 values 文件

在 `values/` 下新建 `qwen3-8b-vllm.yaml`：

```yaml
model: qwen3-8b
workers:
  replicas: 1
  image: nvcr.io/nvidia/ai-dynamo/vllm-runtime:1.7.0
  command: [python3, -m, dynamo.vllm]
  args: [--model, Qwen/Qwen3-8B, --tensor-parallel-size, "1"]
  modelNameArg: --served-model-name
  resources:
    limits:
      nvidia.com/gpu: 1
  nodeSelector:
    gpu-pool: gpu-small-spot
    node.kubernetes.io/instance-type: g6e.xlarge   # 可选：不写的话在 g6 / g6e / g5 里挑一个有容量的
  tolerations:
    - key: nvidia.com/gpu
      operator: Exists
      effect: NoSchedule
```

注意：
- `args` 里**不要写模型名**，chart 会自动加上 `<modelNameArg> <model>`
- 数字参数加引号（`"1"`），因为容器参数都是字符串
- `tolerations` 照抄。所有 GPU 节点池都带 `nvidia.com/gpu` 这个 taint，没有它 pod 不会被调度到 GPU 上
- 其他字段（`terminationGracePeriodSeconds: 90`、`requestTimeout: 600s`）用 chart 的默认值就行。生成特别长的模型，`requestTimeout` 要大于最长的一次生成时间

部署前可以先看一下生成出来的对象：

```bash
helm template qwen3-8b charts/model -f values/qwen3-8b-vllm.yaml
```

## 5. 部署

```bash
./deploy.sh ai-inference-apse3 values/qwen3-8b-vllm.yaml
```

`deploy.sh` 会先确认 `ai-gateway` 是最新的（没有改动就什么都不变），再安装这个模型。会创建两个对象：
- `DynamoGraphDeployment qwen3-8b`（namespace `dynamo`）：这个模型的 worker
- `AIGatewayRoute qwen3-8b`（namespace `ai-gateway`）：请求里 `"model": "qwen3-8b"` 的转到这个 Region 的 Dynamo Frontend

## 6. 等它起来

```bash
K="kubectl --context ai-inference-apse3"
$K -n dynamo get pods -w | grep qwen3-8b                 # Pending → ContainerCreating → Running 1/1
$K get nodeclaims                                        # 正在拉起的 GPU 节点
$K -n dynamo get events --sort-by=.lastTimestamp | grep qwen3-8b
$K -n dynamo logs -f deploy/$($K -n dynamo get deploy -o name | grep qwen3-8b | cut -d/ -f2)
```

第一次启动大致是：拉起 GPU 节点 1–2 分钟（Spot 暂时没有容量的时候会更久，节点池会自动重试），拉镜像几分钟（镜像有十几 GB），然后从 Hugging Face 下载权重、加载到 GPU。模型越大，下载和加载越久。pod 变成 `1/1 Running`（就绪检查是 worker 的 `/health`）之后，就能接请求了。

## 7. 验证

```bash
./smoke-test.sh ai-inference-apse3 mocker-demo qwen3-8b
```

`qwen3-8b` 返回 200 就说明整条路是通的（ALB → AI Gateway → Frontend → 新模型的 worker）。也可以按 [README.md](README.md) 里"手动发一个请求"的方法，用这个模型名发一个请求，看看回答对不对。

## 8. 告诉调用方

- 模型名：`qwen3-8b`
- 哪些 Region 有：在每个要提供这个模型的 Region 都做一遍第 4–7 步（values 文件可以共用；某个 Region 没有这种实例的话，那个 Region 的 values 换一个实例类型）
- 调用方按 SETUP.md 第 6 节的约定接入：收到 503 `model_unavailable` 就切到另一个 Region

## 9. 之后的变更

| 要做的 | 怎么做 |
|---|---|
| 加减副本 | 改 values 里的 `workers.replicas`，再跑一次 `./deploy.sh <context> values/qwen3-8b-vllm.yaml` |
| 换镜像、改引擎参数、换实例 | 改 values，再跑一次 `deploy.sh`。worker pod 会被重建，期间这个模型可能暂时返回 503，调用方会切到别的 Region。最好在流量少的时候做 |
| 下线 | `helm uninstall qwen3-8b -n dynamo --kube-context ai-inference-apse3`。worker 和路由一起删掉，其他模型不受影响。GPU 节点空闲 5 分钟后自动回收 |

## 10. 出问题时

| 现象 | 看哪里 | 常见原因 |
|---|---|---|
| pod 一直 Pending | `kubectl -n dynamo get events`、`kubectl get nodeclaims` | `InsufficientCapacityError`：这个 Region 暂时没有这种 Spot，等一会儿或者换实例类型；`NoCompatibleInstanceTypes` / `incompatible requirements`：`instance-type` 不在节点池的实例族里，或者这个 Region 根本没有这种实例；Spot 配额不够；漏了 toleration |
| pod 反复重启（CrashLoopBackOff） | `kubectl -n dynamo logs <pod> --previous` | 引擎参数写错；显存不够（out of memory）：换更大的 GPU、加卡或者调小上下文长度；引擎版本不支持这个模型 |
| 一直 0/1，没有 Ready | worker 日志 | 还在下载或加载权重，大模型要很久；Hugging Face 下载失败 |
| 请求返回 503 `model_unavailable` | `kubectl -n dynamo get pods`、worker 日志 | 这个模型的 worker 还没就绪，或者全挂了；模型名不一致：请求里的 `model` 和 values 里的 `model` 要是同一个字符串 |
| 请求返回 401 | | API key 不对或者没带 |
