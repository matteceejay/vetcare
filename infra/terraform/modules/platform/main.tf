# Installs the only three things Terraform puts inside the cluster:
#   1. Karpenter (it must exist before any workload nodes)
#   2. Argo CD
#   3. The root "platform" app. From here on Argo CD installs everything else from Git.

variable "cluster_name" { type = string }
variable "karpenter_queue_name" { type = string }
variable "karpenter_version" { type = string }
variable "argocd_chart_version" { type = string }
variable "argocd_apps_chart_version" { type = string }
variable "repo_url" { type = string }
variable "git_branch" { type = string }
variable "platform_values" {
  description = "Environment facts passed to gitops/platform (cluster name, RDS host, bucket names, ...)"
  type        = any
}

# Log in to public ECR so the Karpenter chart pull isn't rate-limited (429).
# Public ECR auth tokens are only issued in us-east-1 (this stack's region).
data "aws_ecrpublic_authorization_token" "this" {}

resource "helm_release" "karpenter" {
  name                = "karpenter"
  namespace           = "kube-system"
  repository          = "oci://public.ecr.aws/karpenter"
  repository_username = data.aws_ecrpublic_authorization_token.this.user_name
  repository_password = data.aws_ecrpublic_authorization_token.this.password
  chart               = "karpenter"
  version             = var.karpenter_version

  values = [yamlencode({
    settings = {
      clusterName       = var.cluster_name
      interruptionQueue = var.karpenter_queue_name
    }
    serviceAccount = { name = "karpenter" }
    nodeSelector   = { "node-role" = "system" }
    controller = {
      resources = {
        requests = { cpu = "250m", memory = "512Mi" }
        limits   = { memory = "512Mi" }
      }
    }
  })]
}

resource "helm_release" "argocd" {
  name             = "argocd"
  namespace        = "argocd"
  create_namespace = true
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = var.argocd_chart_version

  values = [yamlencode({
    global = { nodeSelector = { "node-role" = "system" } }
    configs = {
      params = { "server.insecure" = true } # we reach the UI with kubectl port-forward
      cm = {
        # Lets sync waves between child Applications work (app-of-apps).
        "resource.customizations.health.argoproj.io_Application" = <<-EOT
          hs = {}
          hs.status = "Progressing"
          hs.message = ""
          if obj.status ~= nil and obj.status.health ~= nil then
            hs.status = obj.status.health.status
            if obj.status.health.message ~= nil then
              hs.message = obj.status.health.message
            end
          end
          return hs
        EOT
        # Velero copies the Schedule's labels onto each Backup, so Argo CD counts every backup
        # as part of the velero app. A backup that runs before the team namespaces exist ends
        # PartiallyFailed and would hold the velero app (and every later wave) at Degraded.
        # A backup is a record of the past, not desired state: never let it set app health.
        "resource.customizations.health.velero.io_Backup" = <<-EOT
          hs = { status = "Healthy", message = "" }
          if obj.status ~= nil and obj.status.phase ~= nil then
            hs.message = "backup " .. obj.status.phase
          end
          return hs
        EOT
      }
    }
    controller     = { metrics = { enabled = true } }
    server         = { metrics = { enabled = true } }
    repoServer     = { metrics = { enabled = true } }
    applicationSet = { metrics = { enabled = true } }
  })]

  depends_on = [helm_release.karpenter]
}

resource "helm_release" "root_app" {
  name       = "platform-root"
  namespace  = "argocd"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = var.argocd_apps_chart_version

  values = [yamlencode({
    applications = {
      platform = {
        namespace = "argocd"
        project   = "default"
        source = {
          repoURL        = var.repo_url
          targetRevision = var.git_branch
          path           = "gitops/platform"
          helm           = { valuesObject = var.platform_values }
        }
        destination = { server = "https://kubernetes.default.svc", namespace = "argocd" }
        syncPolicy = {
          automated   = { prune = true, selfHeal = true }
          syncOptions = ["CreateNamespace=true"]
        }
      }
    }
  })]

  depends_on = [helm_release.argocd]
}