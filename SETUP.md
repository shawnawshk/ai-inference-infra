# 搭建指南

下面以 **ap-southeast-3（雅加达）** 为例。ap-south-2（海得拉巴）的步骤完全一样，把文件名和 Region 换成对应的就行。每个 Region 互相独立，可以只搭一个，也可以都搭。

每一步 Terraform 都按同样的方式做：`terraform plan -out=planfile` → 检查 plan → `terraform apply planfile`。

## 1. 准备

### 工具

| 工具 | 版本 | 用途 |
|---|---|---|
| Terraform | ≥ 1.10 | 所有基础设施 |
| AWS CLI | v2 | Terraform 通过 `aws eks get-token` 访问集群；查看资源 |
| kubectl | 跟 EKS 1.37 兼容的版本 | 检查集群 |

Helm 不需要单独装，Terraform 的 helm provider 会处理。

### AWS 账号

- **开通 Region**：ap-southeast-3 和 ap-south-2 都是需要手动开通（opt-in）的 Region。检查命令：`aws ec2 describe-regions --all-regions --query "Regions[?RegionName=='ap-southeast-3'].OptInStatus"`，结果应该是 `opted-in`
- **IAM 权限**：执行 Terraform 的身份要能创建 VPC、EKS、IAM role / policy、S3、Secrets Manager、ACM、KMS。**创建集群的这个身份会自动成为集群管理员**
- **配额**（Service Quotas，每个 Region 单独申请）：
  - `All G and VT Spot Instance Requests`、`All P Spot Instance Requests`：GPU Spot 的 vCPU 上限。p6-b300 一台就是 192 vCPU
  - 要用 Capacity Block 的话，先在 EC2 控制台购买，拿到 reservation ID（`cr-…`）
- **证书**：给这个 Region 的 endpoint 准备一个域名（比如 `api-apse3.example.com`），然后在**同一个 Region** 的 ACM 里申请公网证书（DNS 验证）。还没准备好的话可以先留空，Terraform 会生成一张自签证书，**只能用来测试**

### 这个 Region 用到的版本

| 组件 | 版本 |
|---|---|
| EKS | 1.37，Auto Mode |
| Envoy Gateway | v1.10.0（同时装 Gateway API CRD v1.6.1 experimental） |
| Agent Router（原 Envoy AI Gateway） | v1.3.0 |
| NVIDIA Dynamo platform（operator） | 1.7.0 |
| External Secrets Operator | 2.15.0 |
| Terraform 模块 | `terraform-aws-modules/vpc` ~> 6.9，`terraform-aws-modules/eks` ~> 21.30 |

## 2. 第一步：state 桶（`infra/bootstrap`）

每个 Region 一个 S3 桶，用来存这个 Region 的 Terraform state。这个 root 自己的 state 放在本地，每个 Region 一个 workspace。

```bash
cd infra/bootstrap
terraform init
terraform workspace new ap-southeast-3        # 已经有了就用：terraform workspace select ap-southeast-3
terraform plan -out=planfile -var region=ap-southeast-3
terraform apply planfile
terraform output bucket                       # ai-inference-tfstate-<ACCOUNT_ID>-ap-southeast-3
```

然后把下面四个文件里的 `<ACCOUNT_ID>` 换成你的账号 ID：

- `infra/cluster/envs/ap-southeast-3.backend.hcl`
- `infra/platform/envs/ap-southeast-3.backend.hcl`
- `infra/platform/envs/ap-southeast-3.tfvars`（`state_bucket`）

本地的 `terraform.tfstate.d/` 不要删。这个桶以后要删除，也是靠它。

## 3. 第二步：AWS 资源（`infra/cluster`）

先改 `infra/cluster/envs/ap-southeast-3.tfvars`：

| 变量 | 说明 |
|---|---|
| `name` | 集群名，也是这个 Region 所有资源名字的前缀。**不要超过 20 个字符**，因为 ALB 的名字是 `<name>-ai-gateway`，最长只能 32 个字符 |
| `vpc_cidr` | 新建 VPC 的网段。每个 Region 用不同的网段，方便以后接私网 |
| `alb_certificate_arn` | 第 1 节准备好的 ACM 证书。留空就生成自签证书，只能测试用 |
| `cluster_endpoint_public_access_cidrs` | 谁能访问 EKS API（kubectl / Terraform），建议收紧到办公网或 CI 的出口网段 |
| `api_key_client_id` | 第一个 API key 的名字，默认 `ai-hub` |

```bash
cd infra/cluster
terraform init -backend-config=envs/ap-southeast-3.backend.hcl
terraform plan -out=planfile -var-file=envs/ap-southeast-3.tfvars
terraform apply planfile                       # 约 15 分钟，主要是在建 EKS
```

会创建这些资源：
- VPC：3 个 AZ，私有子网 /20（节点和 pod 用），公有子网 /24（NAT 用），一个 NAT
- EKS 1.37 Auto Mode：带内置的 `general-purpose` 节点池，用来跑所有不需要 GPU 的东西
- Secrets Manager 里的 `<name>/ai-gateway-api-keys`：这个 Region 自己的 API key，格式是 `{"ai-hub": "sk-..."}`
- External Secrets Operator 用的 IAM role 和 Pod Identity：这个 role 只能读上面那一个 secret
- 证书：没有传 `alb_certificate_arn` 的时候，生成自签证书并导入 ACM

配置 kubeconfig：

```bash
aws eks update-kubeconfig --region ap-southeast-3 --name ai-inference-apse3 --alias ai-inference-apse3
kubectl --context ai-inference-apse3 get nodepools        # general-purpose  True
```

## 4. 第三步：集群里的组件（`infra/platform`）

先改 `infra/platform/envs/ap-southeast-3.tfvars`：

| 变量 | 说明 |
|---|---|
| `alb_scheme` | 默认 `internal`：只能在 VPC 里访问（测试，或者通过 Direct Connect / VPN 接入）。改成 `internet-facing`，调用方就能从公网访问 |
| `alb_source_cidrs` | 允许访问这个 endpoint 的网段，默认 `["0.0.0.0/0"]`：不限制来源，只靠 API key 来挡。**改成 `internet-facing` 之后，建议收紧到调用方的出口网段** |
| `capacity_block_reservation_id` | 有 Capacity Block 就填 `cr-…`，会多出一个 `gpu-cb` 节点池 |

```bash
cd infra/platform
terraform init -backend-config=envs/ap-southeast-3.backend.hcl
terraform plan -out=planfile -var-file=envs/ap-southeast-3.tfvars
terraform apply planfile
```

会创建这些资源。Helm 组件写在 `main.tf` 里；集群里的 K8s 对象每个都是 `manifests/` 下的一个 YAML 模板（比如 `alb-ingressclassparams.yaml.tftpl`），由 `manifests.tf` 用 `templatefile()` 填入集群名、证书、网段等，再交给 `kubectl_manifest` 部署。要改某个对象，直接改对应的 YAML 模板就行。

| 资源 | 内容 |
|---|---|
| Helm：Envoy Gateway v1.10.0 | AI Gateway 的数据面和控制面，同时装 Gateway API CRD |
| Helm：Agent Router v1.3.0（CRD + controller） | 按请求体里的 `model` 做路由，提供 `/v1/models`，统计 token |
| Helm：Dynamo platform 1.7.0 | Dynamo operator，负责部署 Frontend 和模型 worker（`DynamoGraphDeployment`） |
| Helm：External Secrets Operator 2.15.0 | 把 Secrets Manager 里的 API key 同步到集群里 |
| NodeClass `gpu` + NodePool `gpu-small-spot`（g6 / g6e / g5）、`gpu-large-spot`（p6-b300 / p5 / p5e / p5en） | GPU Spot 节点池。都带 taint `nvidia.com/gpu=true:NoSchedule` 和标签 `gpu-pool=<池名>`。一份实例族列表所有 Region 共用，某个 Region 没有的实例族不会被拉起来 |
| NodeClass / NodePool `gpu-cb`（可选） | Capacity Block，`capacity-type: reserved`，`consolidateAfter: Never` |
| IngressClassParams / IngressClass / Ingress `ai-gateway-alb` | **这个 Region 的 endpoint**：EKS Auto Mode 根据它创建 ALB，名字是 `<name>-ai-gateway`，默认是 internal。只有 HTTPS 443；idle timeout 600 秒；健康检查打 Envoy 的 `:19003/ready` |
| namespace `ai-gateway`，ClusterSecretStore + ExternalSecret | 每分钟把 Secrets Manager 里的 key 同步成 Secret `ai-gateway/ai-gateway-api-keys` |

## 5. 检查

```bash
K="kubectl --context ai-inference-apse3"
$K get pods -n envoy-gateway-system                              # envoy-gateway Running
$K get pods -n envoy-ai-gateway-system                           # ai-gateway-controller Running
$K get pods -n dynamo-system                                     # dynamo operator Running
$K get pods -n external-secrets                                  # 3 个 Running
$K get nodepools                                                 # general-purpose、gpu-small-spot、gpu-large-spot  True
$K -n ai-gateway get externalsecret ai-gateway-api-keys          # SecretSynced  True
$K -n envoy-gateway-system get ingress ai-gateway-alb            # ADDRESS 就是这个 Region 的 endpoint（internal 时以 internal- 开头）
```

这时 ALB 已经建好了，但**后面还没有目标**（target group 为空）。要等第 6 节里的 AI Gateway 部署好以后，ALB 才会有流量可转。

用了自己的证书的话，在 DNS 里把域名（比如 `api-apse3.example.com`）CNAME 到上面的 ADDRESS。ALB 是 internal 的时候，这个地址解析出来是 VPC 内的私网 IP，只有 VPC 里（或者通过 Direct Connect / VPN 连进来的网络）能访问。

API key 的值：

```bash
aws secretsmanager get-secret-value --region ap-southeast-3 --secret-id ai-inference-apse3/ai-gateway-api-keys --query SecretString --output text
```

新增或轮换 key 直接改 Secrets Manager 里的这个 secret，格式不变，每个 key 一项：`{"ai-hub": "sk-...", "other-client": "sk-..."}`。用 `aws secretsmanager put-secret-value` 写入，大约 1 分钟后同步到集群。Terraform 只负责生成第一个值，之后不会覆盖你写进去的内容。

## 6. 对接约定：AI Gateway 和模型要提供什么

AI Gateway 的配置（Gateway、路由、认证策略）和模型部署在这套基础设施之上。下面这些名字和行为是**两者之间的对接约定**，改了任何一边，都要同步改另一边。[examples/](examples/README.md) 里有一套满足这些约定的 Helm chart，可以直接部署，也可以当参考；上线新模型的步骤见 [examples/NEW-MODEL.md](examples/NEW-MODEL.md)。

### AI Gateway（Envoy Gateway + Agent Router）

| 要求 | 原因 |
|---|---|
| 一个 Envoy Gateway 的 `Gateway`（HTTP 80 listener），它的 `EnvoyProxy` 要设 `spec.provider.kubernetes.envoyService.name: ai-gateway-envoy`，Service 类型用 `ClusterIP` | ALB 的 Ingress 指向的就是 `envoy-gateway-system/ai-gateway-envoy:80`。名字不对，ALB 就没有目标 |
| Envoy 保持默认的 readiness 端口 `19003`（`/ready`） | ALB 的健康检查打这里，因为业务端口上的请求都要带 API key |
| API key 认证：`SecurityPolicy.apiKeyAuth.credentialRefs` 指向 Secret `ai-gateway/ai-gateway-api-keys`，从 `Authorization` header 里取 key | 这个 Secret 由 ESO 从 Secrets Manager 同步过来，新增或吊销 key 都改 Secrets Manager，大约 1 分钟内生效 |
| `EnvoyProxy.spec.filterOrder`：让 `envoy.filters.http.api_key_auth` 排在最前面（比如排在 `envoy.filters.http.custom_response` 前面） | 不这样做的话，Agent Router 的 ext_proc 会排在认证前面，`/v1/models` 不带 key 也能访问 |
| 模型不可用时返回 503（把 Dynamo Frontend 的 404 "Model not found" 改写成 503）：**整个 Gateway 只用一个** `BackendTrafficPolicy`（`responseOverride`），**不要每个模型各配一个** | 每个模型一个 `responseOverride`，会让 Envoy Gateway 为每个模型往 listener 里加一个 filter。上下线模型会改动 listener，Envoy 大约 60 秒后会断开所有旧连接，正在跑的长请求会被截断 |
| 路由的请求超时（`AIGatewayRoute` 的 `timeouts.request`）要大于最长的生成时间，比如 600 秒 | Agent Router 默认是 60 秒，会截断长的流式回答 |

### 模型（NVIDIA Dynamo）

| 要求 | 原因 |
|---|---|
| 一个只包含 Frontend 的 `DynamoGraphDeployment`；每个模型的 worker 单独一个 `DynamoGraphDeployment`，都放在同一个 namespace 里 | 上下线一个模型就是装或卸一个对象，不会影响其他模型 |
| Frontend 设置环境变量 `DYN_NAMESPACE_PREFIX=<这个 K8s namespace>`、`DYN_NAMESPACE_PREFIX_STRICT=false` | Dynamo operator 默认只让 Frontend 发现自己那个 DGD 里的 worker |
| GPU worker：`nodeSelector: {gpu-pool: gpu-small-spot}`（或者 `gpu-large-spot` / `gpu-cb`），加上 toleration `nvidia.com/gpu` `Exists` `NoSchedule`。要固定实例类型，在 nodeSelector 里再加 `node.kubernetes.io/instance-type: <类型>`（比如 `g6e.xlarge`、`p5.48xlarge`），这个类型必须在所选节点池的实例族里 | GPU 节点池都带这个 taint，不加 toleration 的 pod 不会调度到 GPU 上。不指定实例类型时，节点池会在允许的实例族里挑一个有容量的 |
| worker 的 `terminationGracePeriodSeconds` 不超过约 100 秒（我们用 90） | Spot 回收前只有 2 分钟。EKS Auto Mode 收到回收通知后会马上驱逐 pod，worker 会把手上的请求做完再退出，最多等这么久 |
| worker 注册的模型名（vLLM / SGLang 用 `--served-model-name`）和网关路由匹配的模型名一致 | 不一致的话请求找不到模型 |

### 给调用方的约定

- 每个 Region：一个地址（第 5 节的 ALB 地址，或者 CNAME 到它的域名）和一个 API key（`Authorization: Bearer <key>`）。ALB 默认是 internal，调用方要么在 VPC 里，要么通过 Direct Connect / VPN 接进来；要从公网调用，就按第 7 节改成 internet-facing
- OpenAI 兼容接口
- **判断某个模型能不能用，只看返回的是不是 503 `model_unavailable`**，收到就换到另一个 Region 重试。`/v1/models` 只能说明这个 Region 配置了哪些模型，不代表它们现在可用
- 流式请求中途出现 `error` 事件（`type: service_unavailable`）的，要当成这次请求失败

## 7. 测试建议

ALB 默认是 internal，从本机访问不到。测试有两种方式：

**方式一：集群里起一个临时 pod，走完整的 ALB 路径**（ALB → AI Gateway → 后端）

```bash
EP=$(kubectl --context ai-inference-apse3 -n envoy-gateway-system get ingress ai-gateway-alb -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
kubectl --context ai-inference-apse3 run curl --rm -it --image=curlimages/curl --restart=Never -- \
  curl -sk https://$EP/v1/models -H "Authorization: Bearer <key>"
```

AI Gateway 还没部署的时候，这里会返回 503 "Backend service does not exist"。这是 ALB 自己的回复，说明从 ALB 到安全组这一段都是通的。

**方式二：从本机 port-forward 到 AI Gateway 的 Envoy Service**（跳过 ALB，适合调试网关本身）

```bash
kubectl --context ai-inference-apse3 -n envoy-gateway-system port-forward svc/ai-gateway-envoy 18080:80
curl -s http://localhost:18080/v1/models -H "Authorization: Bearer <key>"
```

**部署了 examples/ 的话**：`examples/smoke-test.sh` 会用方式一把整条链路检查一遍（API key、每个模型 200、模型没有 worker 时 503、恢复后 200），见 [examples/README.md](examples/README.md)。

**要对外开放时**：把 `alb_scheme` 改成 `internet-facing`，`alb_source_cidrs` 收紧到调用方的出口网段，再跑一遍 plan → apply。**ALB 会被重建，地址也会变**（不再以 `internal-` 开头），DNS 要跟着更新。

**GPU 节点池**：起一个带 `nvidia.com/gpu: 1`、`nodeSelector: {gpu-pool: gpu-small-spot}` 和对应 toleration 的 pod，跑 `nvidia-smi`。Auto Mode 大约 1 分钟内会拉起一台 Spot GPU 节点；pod 跑完、节点空闲 5 分钟后会自动回收。

## 8. 第二个 Region

按同样的步骤再做一遍，用 `ap-south-2` 的配置文件：
- bootstrap：`terraform workspace new ap-south-2`，`-var region=ap-south-2`
- cluster / platform：`terraform init -reconfigure -backend-config=envs/ap-south-2.backend.hcl`，`-var-file=envs/ap-south-2.tfvars`。**一定要加 `-reconfigure`**，因为每个 Region 的 backend 都不一样
- kubeconfig 的名字用 `ai-inference-aps2`

两个 Region 的 API key 是各自生成的，彼此不一样。调用方要分别配置。

## 9. 删除（顺序反过来）

1. 先删掉 AI Gateway 和模型（第 6 节里的那些对象；用的是 examples/ 的话，见 examples/README.md 的“删除”）
2. `infra/platform`：`terraform destroy -var-file=envs/ap-southeast-3.tfvars`。删除 Ingress 时，Auto Mode 会把 ALB 一起删掉
3. `infra/cluster`：`terraform destroy -var-file=envs/ap-southeast-3.tfvars`。如果 ALB 没删干净，VPC 会删不掉，这时先手动删掉 ALB。API key 的 secret 删除后会保留 7 天，7 天内不能用同一个名字（同一个 `name`）重新创建，要么换一个 `name`，要么用 `aws secretsmanager restore-secret` 恢复它
4. `infra/bootstrap`：只有这个 Region 完全不要了才删。桶开了版本控制，要先清空所有版本

## 10. 运行中需要知道的事

- **Spot 回收**：只有 2 分钟回收通知才会触发 EKS Auto Mode 的下线流程：驱逐 pod、申请替换节点，drain 完成后终止实例。Rebalance recommendation 只会记录一条事件，不会触发任何动作。被回收以后，同一个 Region 有可能暂时拉不到替换的 GPU，这时那个模型会返回 503，由调用方切到另一个 Region
- **GPU 冷启动**：一个 vLLM worker 从调度到能接请求大约 10 分钟，其中拉镜像大约 4 分钟。把镜像放进每个 Region 自己的 ECR 会快一些。注意 ECR pull-through cache 不支持 `nvcr.io`，需要自己把镜像推进去
- **GPU 驱动**：由 EKS Auto Mode 管理，不能自己选（目前是 580 系列，对应 CUDA 13.0）。选推理引擎镜像时要确认它能在这个驱动上跑
- **EKS Auto Mode 的 Gateway API**：这里没有用。ALB 是通过 Ingress 创建的，因为 Auto Mode 的 Gateway API 要先在集群上打开一个开关，而 Terraform AWS provider 目前还不支持这个字段
