# Báo cáo Day 16 · Triển khai chatbot trên cloud

## Lượt chạy

| Trường | Giá trị |
| --- | --- |
| Họ tên và MSSV | Nguyễn Phi Hoàng · 2A202603952 |
| Cloud và cách triển khai | AWS · Terraform · ECS trên Fargate (`aws/lab.sh deploy-tf v1`) |
| Tên lab và Region | `day16-hoang-tf` · `us-east-1` |
| Release, provider và model | `v1` · `openrouter` · `openai/gpt-4.1-mini` |
| Image digest | `sha256:38c7c84abd9ce530f2d2d112b9d02af6e457c5fda6c64b47b8c9fb87dc953e5d` |

*Account ID và địa chỉ IP cá nhân đã được che (`<ACCOUNT_ID>`, `<STUDENT_IP>`); toàn bộ bằng chứng gốc nằm trong `evidence/` trên máy local.*

Chuỗi lệnh của lượt chạy (chạy từ gốc repo, cùng một terminal; secret ARN đã che account):

```bash
export AWS_PROFILE=kodekloud AWS_REGION=us-east-1 LAB_NAME=day16-hoang-tf AWS_PAGER=""
ARN="$(./aws/lab.sh create-secret)"                    # 10:08 UTC  — tạo secret Secrets Manager chứa key từ .env
AWS_LLM_SECRET_ARN="$ARN" ./aws/lab.sh deploy-tf v1     # 10:08–10:15 UTC — build/push ECR + terraform apply
./aws/lab.sh endpoint                                   # 10:15 UTC — URL của task Fargate
./aws/lab.sh verify                                     # 10:16 UTC — health, /version, /chat
./aws/lab.sh logs                                       # 10:16 UTC — CloudWatch tail /ecs/day16-hoang-tf
./aws/lab.sh destroy-tf                                 # 10:16–10:18 UTC — thu hồi hạ tầng
```

Bằng chứng tương ứng (lưu local, đã bị `.gitignore` chặn khỏi git):

| Bước | Tệp log |
| --- | --- |
| Tạo secret runtime | `evidence/create-secret.log` |
| Deploy: terraform apply, build/push image, service stable | `evidence/deploy.log` |
| Verify API (`endpoint` + `verify`) | `evidence/verify.log` |
| CloudWatch `chat_ok` | `evidence/cloudwatch.log` |
| Cleanup + kiểm tra sau dọn | `evidence/cleanup.log` |

## Deploy và kiểm chứng API

Dòng xác nhận deploy (Terraform apply cuối cùng, 2026-11-30 ~10:15 UTC):

```text
Deployed v1 (sha256:38c7c84abd9ce530f2d2d112b9d02af6e457c5fda6c64b47b8c9fb87dc953e5d). Run aws/lab.sh endpoint to get the task URL.
```

Endpoint của task Fargate: `http://54.80.1.188:8080` (IP public tạm của ENI task). Service ECS đạt trạng thái stable (trích `evidence/deploy.log`):

```text
aws_ecs_service.chatbot[0]: Creation complete after 50s [id=arn:aws:ecs:us-east-1:<ACCOUNT_ID>:service/day16-hoang-tf/chatbot]
Apply complete! Resources: 0 added, 1 changed, 0 destroyed.
```

Task definition pin image theo digest: `…/day16-hoang-tf@sha256:38c7c84a…` (tag `v1` của ECR là IMMUTABLE). Kết quả `DAY16_SMOKE` từ lượt gọi cloud thật (`aws/lab.sh verify`, gọi `/healthz`, `/version`, `/chat`):

```json
DAY16_SMOKE {"status": "ok", "version": "v1", "model": "openai/gpt-4.1-mini", "provider": "openrouter", "request_id": "1303d6cf32ca45708599751c347c492f", "reply": "Theo ghi chú Day 16, triển khai chatbot trên cloud gồm các bước chính sau:\n\n- Trên AWS: Lưu trữ image trên ECR, lên lịch dịch vụ với ECS, dùng Fargate để cung cấp compute, và nhận logs bằng CloudWatch.\n- Trên Google Cloud: Lưu trữ image trên Artifact Registry, phục vụ container bằng Cloud Run, và nhận logs qua Cloud Logging.\n- Về xử lý secret: Cung cấp thông tin đăng nhập khi container khởi động, không để giá trị của chúng trong image và logs của ứng dụng."}
```

Câu trả lời đến từ lời gọi LLM thật (OpenRouter) thực hiện bên trong task ECS Fargate; kết quả smoke test local không được dùng thay thế. Log của chính task đó (trích `evidence/cloudwatch.log`) xác nhận đủ chuỗi verify:

```text
agent_ready version=v1 provider=openrouter model=openai/gpt-4.1-mini
<STUDENT_IP>:22322 - "GET /healthz HTTP/1.1" 200 OK
<STUDENT_IP>:58446 - "GET /version HTTP/1.1" 200 OK
<STUDENT_IP>:65093 - "POST /chat HTTP/1.1" 200 OK
```

## Đối chiếu log

Dòng `chat_ok` trong CloudWatch Logs (log group `/ecs/day16-hoang-tf`, stream `ecs/chatbot/7f3fc0535df6490dbf272c00ad242ea0` — chính là task ECS đã phục vụ request):

```text
2026-11-30T10:16:10.444000+00:00 ecs/chatbot/7f3fc0535df6490dbf272c00ad242ea0 INFO:     chat_ok request_id=1303d6cf32ca45708599751c347c492f version=v1 latency_ms=5694 tool_calls=3
```

- `request_id` khớp chính xác `request_id` trong response `/chat` ở trên.
- Release: `v1`; số tool calls: `3`; latency: `5694 ms`.
- Dòng lân cận `<STUDENT_IP>:65093 - "POST /chat HTTP/1.1" 200 OK` xác nhận request đi từ máy sinh viên (IP khớp rule SG `<STUDENT_IP>/32`).

## Danh tính, đường request và secret

**Danh tính triển khai vs danh tính runtime.** Người triển khai là IAM user sandbox `kk_labs_user_…` (AWS CLI profile `kodekloud`): danh tính chạy Terraform + AWS CLI, nắm quyền tạo/hủy VPC, ECR, ECS, IAM role, secret. Runtime không kế thừa danh tính này: container chạy chatbot không mang credential của user; các thao tác nền tảng của ECS được thực hiện qua IAM task execution role `iam_role_day16-hoang-tf-execution`, còn bản thân ứng dụng chỉ gọi HTTPS ra OpenRouter bằng API key và không gọi AWS API nào.

**Execution role vs task role.** Execution role là role mà nền tảng ECS dùng *thay mặt task* lúc khởi động: kéo image từ ECR, đọc secret để inject, ghi log sang CloudWatch (các quyền này gắn qua AWS-managed `AmazonECSTaskExecutionRolePolicy` và `SecretsManagerReadWrite` — xem ghi chú tương thích bên dưới). Task role là danh tính IAM của chính process trong container khi nó gọi AWS API; app này không cần nên task definition chỉ có execution role.

**Đường request.** Máy sinh viên (IP public `<STUDENT_IP>`) → Internet → public IPv4 của ENI task Fargate `54.80.1.188:8080` → security group chỉ cho TCP 8080 từ `<STUDENT_IP>/32` → uvicorn trong container xử lý `/chat` → agent LangChain gọi tool `lookup_lab_topic` rồi gọi HTTPS (egress 443) tới OpenRouter → response JSON trả về máy sinh viên.

**Runtime nhận key từ đâu.** Key LLM nằm trong AWS Secrets Manager (secret `day16/day16-hoang-tf/llm-api-key/openrouter`, do `aws/lab.sh create-secret` tạo từ `.env` và không bao giờ in ra terminal). Task definition khai báo `secrets: [{name: "LLM_API_KEY", valueFrom: "<secret ARN>"}]`; khi task khởi động, ECS lấy giá trị bằng `secretsmanager:GetSecretValue` (qua execution role) và đặt vào biến môi trường `LLM_API_KEY` trong container. Key không nằm trong image, không nằm trong Terraform state (state chỉ chứa ARN của secret), không xuất hiện trong log.

**Image pull.** Image được build bằng Docker Buildx (linux/amd64) và push vào ECR repo riêng tư `day16-hoang-tf` (tag IMMUTABLE). Task definition pin theo **digest** `…@sha256:38c7c84a…` chứ không theo tag, nên task luôn chạy đúng bytes đã build. Fargate pull image bằng quyền `ecr:GetAuthorizationToken/BatchCheckLayerAvailability/GetDownloadUrlForLayer/BatchGetImage` của execution role.

**Log đến CloudWatch thế nào.** Container dùng log driver `awslogs` với `awslogs-group=/ecs/day16-hoang-tf`, `awslogs-region=us-east-1`, stream prefix `ecs`; mọi stdout/stderr của uvicorn đi thẳng vào log stream theo task. Việc ghi stream dùng quyền `logs:CreateLogStream`/`logs:PutLogEvents` của execution role.

**Tương quan request.** Hàm `/chat` sinh `request_id` (UUID4 hex) và trả về trong response; cùng ID đó được ghi trong dòng log `chat_ok request_id=… version=… latency_ms=… tool_calls=…`. Nhờ vậy một request ở API và dòng log tương ứng ở CloudWatch đối chiếu được 1-1 (bằng chứng ở trên khớp `1303d6cf32ca45708599751c347c492f`).

## Dọn tài nguyên

Lệnh dọn (từ gốc repo, đúng nhánh Terraform đã deploy):

```bash
./aws/lab.sh destroy-tf
```

Kết quả thật (destroy chạy 10:16:42 → hoàn tất 10:18:50 UTC):

```text
Destroy complete! Resources: 17 destroyed.
cleanup_ok lab=day16-hoang-tf
```

Secret lab (tự tạo theo hướng dẫn `aws/README.md` §5) đã được xóa:

```text
day16/day16-hoang-tf/llm-api-key/openrouter   (aws secretsmanager delete-secret --force-delete-without-recovery)
```

Kiểm tra sau khi dọn bằng AWS CLI (trích `evidence/cleanup.log`):

```text
-- ecs clusters --                 (không còn)
-- ecr repos matching lab --       (không còn)
-- vpcs matching lab tag --        (không còn)
-- iam roles matching lab --       (không còn)
-- secrets matching lab --         (không còn)
-- cloudwatch log groups matching lab --  /ecs/day16-hoang-tf   ← còn sót, xem ghi chú bên dưới
-- ssm params matching lab --      /day16/terraform/day16-hoang-tf-probekey  ← artifact probe, xem ghi chú bên dưới
```

Terraform state sau `destroy-tf` không còn resource nào của lab; task definition chuyển sang INACTIVE (ECS chỉ deregister, không xóa hẳn task definition — hành vi chuẩn của dịch vụ).

**Tài nguyên còn sót (do sandbox chặn xóa, đã minh bạch):** log group CloudWatch `/ecs/day16-hoang-tf` (rỗng, task đã dừng ghi) — sandbox deny `logs:DeleteLogGroup`; và 2 artifact của bước thăm dò quyền trước deploy: customer-managed policy `day16-hoang-tf-probe-pol` (không gắn vào role nào, chỉ cấp `logs:CreateLogStream`) và SSM parameter `/day16/terraform/day16-hoang-tf-probekey` (giá trị đã được ghi đè thành `scrubbed-no-secret`, không chứa key) — deny `iam:DeletePolicy` và `ssm:DeleteParameter(s)`. Các tài nguyên KodeKloud và của người dùng khác không bị tác động.

## Phần tự chọn hoặc lỗi còn gặp

L4 (v1 → v2 → v1) không thực hiện theo yêu cầu bỏ qua phần tùy chọn.

**Lỗi gặp trong quá trình deploy và cách xử lý gốc:**

1. Sandbox KodeKloud deny `iam:PutRolePolicy` (inline role policy) → Terraform ban đầu fail khi tạo `aws_iam_role_policy`. Chuyển sang `aws_iam_role_policy_attachment` gắn AWS-managed policies (`AmazonECSTaskExecutionRolePolicy` cho ECR pull + CloudWatch logs; `SecretsManagerReadWrite` cho đọc secret). Đây là thay đổi cục bộ trong `aws/terraform/main.tf`, giữ nguyên kiến trúc dự kiến (cùng trust policy, cùng phạm vi quyền theo mức managed policy chuẩn của ECS).
2. Sandbox deny `ssm:DeleteParameter/DeleteParameters` → nếu dùng SSM SecureString mặc định, `destroy-tf` sẽ fail ở bước `remove_lab_parameters` và không bao giờ in `cleanup_ok`. Chuyển sang phương án mà repo hỗ trợ sẵn (`aws/README.md` §4): secret runtime trong **AWS Secrets Manager** qua `AWS_LLM_SECRET_ARN`, có bước dọn riêng và đã dọn sạch.
3. Sandbox deny `logs:PutRetentionPolicy` và `logs:DeleteLogGroup` → log group không thể do Terraform quản lý (tạo được nhưng không đặt retention, không xóa được). Log group `/ecs/day16-hoang-tf` được tạo ở lần apply đầu và được tham chiếu literal trong task definition; đã `terraform state rm` để `destroy-tf` hoàn tất sạch phần còn lại.
4. Tên role giữ tiền tố `iam_role_` (`iam_role_day16-hoang-tf-execution`) — tương thích quy ước KodeKloud; thăm dò thực tế cho thấy `iam:CreateRole` được phép với mọi tên, tiền tố không bắt buộc.

**Điều chỉnh tương thích Windows (Git Bash + tool Windows-native):** script bash được chuẩn hóa LF (repo checkout ra CRLF do `autocrlf=true`); đặt `MSYS2_ARG_CONV_EXCL="/day16;/ecs;Key="` để MSYS không đổi các arg path của AWS CLI (`/day16/...`, `/ecs/...`, `Key=...Values=/...`) trong khi `-chdir`/`-state=/c/...` vẫn được đổi sang path Windows; `TMPDIR` trỏ tới thư mục Windows để `file://$tmp` của AWS CLI hoạt động. Terraform 1.17.2, AWS CLI 2.42.6, Python 3.15.2, jq 1.8.2, Docker Desktop + buildx v0.34.1.

**Tệp evidence local:** `evidence/deploy.log`, `evidence/verify.log`, `evidence/cloudwatch.log`, `evidence/cleanup.log`, `evidence/create-secret.log` (chưa commit; `.gitignore` đã khoá `evidence/` và `.env`).
