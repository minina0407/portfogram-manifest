# PortfoGram Kubernetes 운영 기준

## 스케줄링과 종료

| PriorityClass | 값 | 적용 대상 |
| --- | ---: | --- |
| `platform-critical` | 100000 | Argo Rollouts 등 핵심 애드온 |
| `workload-high` | 10000 | API, 인증, Redis |
| `workload-default` | 1000 | 우선순위를 생략한 Pod의 전역 기본값 |
| `workload-batch-low` | 100 | 배치와 Locust 부하 테스트 |

배치와 부하 테스트는 `preemptionPolicy: Never`로 다른 Pod를 선점하지 않는다. LocustTest 0.4.0에 우선순위 필드가 없어 [Kubernetes 1.36의 MutatingAdmissionPolicy](https://kubernetes.io/docs/reference/access-authn-authz/mutating-admission-policy/)가 `load-testing`에서 Locust 이미지로 Job을 생성할 때만 템플릿을 수정한다.

Spring과 배치는 쓰기 가능한 `/tmp`의 `emptyDir.sizeLimit`을 기본 256Mi로 제한해 노드 디스크 고갈 위험을 줄인다. Pod가 삭제되면 업로드도 사라지므로 여러 복제본이 공유할 파일은 객체 스토리지에 보관한다. 새 버전의 Pod끼리 분산하도록 Deployment는 `pod-template-hash`, Rollout은 `rollouts-pod-template-hash`를 사용한다. 기동 확인 후 readiness와 liveness는 추가 지연 없이 시작한다.

## Pod 승인과 통신

| 검사 | 적용 범위와 기준 |
| --- | --- |
| PSA | `portfogram`과 `redis`에는 restricted를 강제한다. 비루트 실행, 권한 상승 금지, capability 제거, seccomp를 검사한다. `observability`는 baseline을 강제하고 restricted 위반을 감사·경고한다. |
| ValidatingAdmissionPolicy | `portfogram.io/policy-enforced=true`인 네임스페이스의 Pod 생성 시 적용한다. 일반·초기화 컨테이너의 이미지 태그, 허용 출처, CPU·메모리 요청량과 상한을 검사하고 서비스 계정 토큰 자동 마운트를 금지한다. |

`portfogram`은 송수신을 기본 차단한다. 서비스별 정책으로 필요한 경로를 열고 배치는 CoreDNS(UDP/TCP 53), Redis(6379), OTLP(4317), 사설망 MySQL(3306)로만 송신한다.

`observability` 내부 통신을 허용하고 외부에서는 앱의 Collector 접근(4317·4318), ingress-nginx의 Grafana 접근(3000), 아래 사전 분석 경로를 허용한다. 노드 로그 수집기가 hostPath를 사용한다면 [PSA baseline](https://kubernetes.io/docs/concepts/security/pod-security-standards/)과 충돌하므로 별도 검토가 필요하다.

사전 분석은 `argo-rollouts` 네임스페이스에서 해당 Helm 릴리스의 `rollouts-controller` Pod만 요청할 수 있다. 네임스페이스와 Pod 조건을 같은 `from` 항목에 두어 두 조건을 모두 검사한다. 각 환경의 정책은 Service가 전달하는 **Pod 포트**에 적용한다.

| 환경 | AnalysisTemplate의 Service | 허용 대상 |
| --- | --- | --- |
| dev | `prometheus.observability:9090` | `app=prometheus` TCP 9090 |
| prod | `thanos-query.observability:9090` | `app=thanos-query` TCP 10902 |

`bash scripts/check-rollouts-analysis.sh`는 Helm과 Kustomize로 컨트롤러 라벨, 분석 주소, Service와 Pod 포트, 정책을 대조한다. 실제 클러스터에서는 NetworkPolicy를 지원하는 CNI가 필요하다. 이 규칙은 TCP 연결을 제어하며 HTTP 경로를 구분하지 않는다.

HTTP-01 인증서 발급용 임시 Pod도 `portfogram`의 승인 정책과 기본 차단을 적용받으므로 운영 전 인증서 갱신 경로를 별도로 확인한다.

## EKS와 스토리지

[EKS 1.36](https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions-standard.html)에 고정하고 제어면 로그 5종을 수집한다. VPC CNI에 [네트워크 정책 적용](https://docs.aws.amazon.com/eks/latest/userguide/cni-network-policy-configure.html)을 켜고 Prefix Delegation으로 ENI의 IP 슬롯 소모를 줄인다. 서브넷에 연속된 /28 공간이 필요하다. `ng-system`의 `CriticalAddonsOnly` taint로 일반 Pod를 차단하고 `ng-general`은 세 가용 영역을 사용한다. 애드온은 toleration과 노드 선호도를 함께 설정한다.

새 영속 볼륨은 필요에 따라 암호화한 `gp3-retain`을 선택한다. 첫 소비자의 배치 위치에 맞춰 볼륨을 만들며 PVC 삭제 후에도 데이터와 비용이 남으므로 운영자가 직접 회수한다. 기존 `gp3`와 PVC는 자동 전환하지 않는다.

## Argo CD 권한 경계

| AppProject | 권한 |
| --- | --- |
| `platform-infra` | 매니페스트 저장소와 공식 차트 저장소 6곳에서 시스템·공유 네임스페이스 및 클러스터 리소스를 관리한다. |
| `tenant-portfogram` | 매니페스트 저장소에서 `portfogram`에만 배포한다. 클러스터 리소스와 ResourceQuota, LimitRange, Role, RoleBinding을 차단한다. 서비스 NetworkPolicy는 허용한다. |

프로젝트를 먼저 등록한 뒤 루트 Application을 적용한다. 연쇄 삭제는 API·인증·배치에만 설정해 애드온과 상태 저장소를 보호한다. Event와 EndpointSlice 감시를 제외해 API 서버와 컨트롤러의 부하를 줄인다.
