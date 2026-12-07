# 示例：AI Gateway 和模型

在搭好的基础设施（[SETUP.md](../SETUP.md) 第 2–5 步）上，部署一套能直接用的 AI Gateway 和两个示例模型，然后跑一遍端到端检查。这里的配置都满足 SETUP.md 第 6 节的对接约定，可以直接用，也可以当作写自己部署配置的参考。

## 内容

```
charts/
  ai-gateway/   每个 Region 装一次：AI Gateway（Gateway、API key 认证、模型不可用时返回 503）和 Dynamo Frontend
  model/        每个模型装一次：这个模型的 Dynamo worker，和它在 AI Gateway 上的路由
values/
  mocker.yaml             mocker-demo：Dynamo mocker，像模型一样回答，但不需要 GPU
  qwen3-0-6b-sglang.yaml  qwen3-0-6b：Qwen/Qwen3-0.6B，SGLang，1 张 GPU（gpu-small-spot）
deploy.sh       安装 ai-gateway，再安装命令行里给的模型
smoke-test.sh   端到端检查：API key、每个模型 200、模型没有 worker 时 503、恢复后 200
NEW-MODEL.md    上线一个新模型的步骤
```

需要额外装的工具：Helm 3 或更新版本。

## 部署

```bash
cd examples
./deploy.sh ai-inference-apse3 values/mocker.yaml values/qwen3-0-6b-sglang.yaml
kubectl --context ai-inference-apse3 -n dynamo get dgd,pods
```

- `mocker-demo` 跑在内置的 `general-purpose` 节点池上，1–2 分钟就能用
- `qwen3-0-6b` 第一次启动大约要 10 分钟：先拉起一台 GPU Spot 节点，再拉镜像（很大），最后从 Hugging Face 下载模型。Spot 暂时没有容量的时候，pod 会一直 Pending，节点池会自动重试，可以用 `kubectl get events -n dynamo` 看原因

以后加模型，用同一条命令带上新模型的 values 文件就行，已经装好的不受影响。下线一个模型：`helm uninstall <模型名> -n dynamo`。

## 检查

```bash
./smoke-test.sh ai-inference-apse3 mocker-demo qwen3-0-6b
```

脚本会在集群里起一个临时的 curl pod，通过 ALB 发请求（ALB 默认是 internal，从本机访问不到）。API key 从集群里的 Secret `ai-gateway/ai-gateway-api-keys` 读。检查的内容：

| 检查 | 期望 |
|---|---|
| 不带 key、key 不对、`/v1/models` 不带 key | 401 |
| 每个模型发一个 chat completion | 200 |
| 第一个模型缩到 0 个 worker | 503 `model_unavailable` |
| 再扩回 1 个 worker | 恢复成 200 |

缩容和恢复只对第一个模型做，所以第一个放 `mocker-demo`，它几秒钟就能回来。全部通过最后打印 `PASS`。

手动发一个请求：

```bash
EP=$(kubectl --context ai-inference-apse3 -n envoy-gateway-system get ingress ai-gateway-alb -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
kubectl --context ai-inference-apse3 run curl --rm -it --image=curlimages/curl --restart=Never -- \
  curl -sk https://$EP/v1/chat/completions -H "Authorization: Bearer <key>" -H 'Content-Type: application/json' \
  -d '{"model":"qwen3-0-6b","messages":[{"role":"user","content":"你好"}],"max_tokens":64}'
```

## 上线自己的模型

见 [NEW-MODEL.md](NEW-MODEL.md)：选引擎镜像、选 GPU 和节点池、写 values 文件、部署、验证、告诉调用方，以及之后怎么扩缩、变更和下线。

## 删除

```bash
helm uninstall qwen3-0-6b mocker-demo ai-gateway -n dynamo --kube-context ai-inference-apse3
```

GPU 节点空闲 5 分钟后会自动回收。
