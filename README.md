# portfogram-manifest

PortfoGram의 API, 인증, 통계 배치 세 서비스와 공용 인프라를 관리하는 Argo CD 매니페스트 저장소입니다.

## 주요 구조

- `argocd/bootstrap/`: External Secrets Operator, Argo Rollouts, Image Updater, OTel Operator, Ingress, cert-manager
- `argocd/applications/`: App-of-Apps 기반 서비스·인프라 Application (`sync-wave`로 순서 제어)
- `apps/portfogram-shared/`: `Namespace`, `ClusterSecretStore`(AWS Secrets Manager + IRSA), `ExternalSecret`, `ResourceQuota`, `LimitRange`
- `apps/spring-boot/`: 공용 Helm 차트 (`Deployment`/`Rollout`, `AnalysisTemplate`, `PodDisruptionBudget`, `HorizontalPodAutoscaler`, `NetworkPolicy`)
  - `values-portfogram-api-dev.yaml`: **Argo Rollouts Blue-Green + Prometheus `AnalysisTemplate`**
  - `values-portfogram-auth-dev.yaml`: **RollingUpdate (`maxUnavailable: 0`) + Graceful Shutdown**
  - `values-prod.yaml`: 운영 환경 Blue-Green + HA(`PDB`, `HPA`, AZ 분산)
- `apps/batch/`: `portfogram-batch` Kubernetes `CronJob` (`concurrencyPolicy: Forbid`, `activeDeadlineSeconds`)
- `apps/monitoring/`: Prometheus · Thanos · Alertmanager · Loki · Tempo · Grafana · OTel Collector (`overlays/dev` vs `overlays/prod` HA/PDB 분리)
- `apps/redis/`에서 Redis 이미지 버전, 비루트 실행, 상태 검사, 리소스 한도와 `ExternalSecret`을 관리합니다.
- `infrastructure/secrets-local.example.yaml`: 로컬 kind/minikube 테스트용 플레이스홀더 템플릿

## 보안 원칙

- 저장소에 평문 `kind: Secret` 및 Slack Webhook URL을 두지 않습니다. 모든 비밀값은 **External Secrets Operator(AWS Secrets Manager + IRSA)**로 동기화합니다.
- `validate-manifests.yml` CI가 `helm lint`/`template`, `kubectl kustomize`, 평문 `Secret`/Webhook 커밋 차단을 매 PR마다 검증합니다.
- 세 서비스 모두 비루트 실행과 읽기 전용 루트 파일시스템을 사용하고 서비스 계정 토큰 자동 마운트를 끕니다. `NetworkPolicy`로 필요한 통신만 허용합니다. API와 인증 서비스는 종료 전 `preStop`에서 5초간 대기합니다.

## 로컬 검증

```bash
helm lint apps/spring-boot -f apps/spring-boot/values-portfogram-api-dev.yaml
kubectl kustomize --enable-helm apps/monitoring/overlays/prod > /dev/null
```
