# AI 推理服务：每个 Region 一套独立的基础设施

这个仓库用 Terraform 在 AWS 上为每个 Region 搭一套**完全独立**的 GPU 推理基础设施：EKS Auto Mode 集群、GPU 节点池（Spot 优先，Capacity Block 保底）、AI Gateway 和 NVIDIA Dynamo 需要的平台组件，以及作为这个 Region 入口的 ALB（默认 internal，可以改成 internet-facing）。

每个 Region 各自暴露一个 endpoint，调用方（比如统一接入平台后面的 LiteLLM）分别接每个 Region，Region 之间怎么切换由调用方决定。Region 之间没有互联，也不共享状态。

## 架构图

| 图 | 内容 |
|---|---|
| [`diagrams/L1-overview/arch.png`](diagrams/L1-overview/arch.png) | 概览：外部用户 → 统一接入平台 → 每个 Region 的 endpoint → 模型副本 → GPU |
| [`diagrams/L2-aws-architecture/arch.png`](diagrams/L2-aws-architecture/arch.png) | AWS 侧：每个 Region 的 ALB → AI Gateway → Dynamo Frontend → 模型 worker，Karpenter 和 GPU 节点池，每个 Region 的 ECR |

每张图都有 `.png` 和 `.svg` 两种格式。

## 目录

```
infra/
  bootstrap/   每个 Region 一个 S3 state 桶
  cluster/     AWS 资源：VPC、EKS Auto Mode、API key（Secrets Manager）、ESO 的 Pod Identity、ALB 证书
  platform/    集群里的东西：Envoy Gateway、Agent Router、Dynamo platform、External Secrets Operator，
               GPU NodePool、ALB（Ingress）、API key 同步（ExternalSecret）
    manifests/ 上面这些 K8s 对象的 YAML 模板，一个对象一个文件，由 manifests.tf 用 templatefile() 填值
    envs/      每个 Region 一份配置：ap-southeast-3、ap-south-2
examples/      示例：AI Gateway 和两个模型（mocker、SGLang 小模型）的 Helm chart，部署脚本和端到端检查
diagrams/      架构图
SETUP.md       一步步的搭建指南
```

## 开始

见 [SETUP.md](SETUP.md)。基础设施搭好后，用 [examples/](examples/README.md) 部署 AI Gateway 和示例模型。
