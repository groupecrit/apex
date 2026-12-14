variable "aws_region" {
  description = "Region AWS d'Apex."
  type        = string
  default     = "eu-west-3"
}

variable "availability_zone" {
  description = "Zone de disponibilite de l'instance et de son volume de donnees (ils doivent etre dans la meme)."
  type        = string
  default     = "eu-west-3a"
}

variable "tooling_account_id" {
  description = "Compte groupe-crit-tooling, qui heberge Apex."
  type        = string
  default     = "330328490458"
}

variable "tooling_profile" {
  description = "Profil AWS local pour le compte tooling. Null en CI (identifiants OIDC)."
  type        = string
  default     = null
}

variable "shared_services_account_id" {
  description = "Compte groupe-crit-sharedservices (zone crit-atlas.com, pool Cognito)."
  type        = string
  default     = "288081704369"
}

variable "shared_services_profile" {
  description = "Profil AWS local pour le compte shared-services (utilise si shared_services_role_arn est null)."
  type        = string
  default     = "groupe-crit-sharedservices"
}

variable "shared_services_role_arn" {
  description = "Role a endosser dans shared-services (CI). Null en local : le profil est utilise."
  type        = string
  default     = null
}

variable "github_repository" {
  description = "Depot GitHub autorise a deployer Apex (owner/nom)."
  type        = string
  default     = "groupecrit/apex"
}

variable "github_deploy_environment" {
  description = "Environnement GitHub dont les jobs peuvent endosser le role de deploiement."
  type        = string
  default     = "production"
}

variable "site_domain" {
  description = "Adresse publique d'Apex."
  type        = string
  default     = "apex.crit-atlas.com"
}

variable "route53_zone_name" {
  description = "Zone Route 53 (compte shared-services) qui recoit l'enregistrement de site_domain."
  type        = string
  default     = "crit-atlas.com"
}

variable "cognito_user_pool_id" {
  description = "Pool Cognito partage dev-crit-atlas (compte shared-services), le meme que le catalogue."
  type        = string
  default     = "eu-west-3_XicSqA0U0"
}

variable "cognito_domain" {
  description = "Domaine Hosted UI du pool Cognito."
  type        = string
  default     = "devcritatlas.auth.eu-west-3.amazoncognito.com"
}

variable "cognito_identity_providers" {
  description = "Fournisseurs d'identite proposes a la connexion SSO. CritAD = annuaire CRIT. Ajouter \"COGNITO\" pour autoriser aussi les comptes propres au pool."
  type        = list(string)
  default     = ["CritAD"]
}

variable "sso_session_minutes" {
  description = "Duree de validite de la connexion SSO devant Apex (jeton d'identite Cognito, 5 a 1440 min)."
  type        = number
  default     = 480
}

variable "instance_type" {
  description = "Type d'instance EC2."
  type        = string
  default     = "t3.medium"
}

variable "root_volume_gb" {
  description = "Taille du volume systeme (OS, Docker, images)."
  type        = number
  default     = 10
}

variable "data_volume_gb" {
  description = "Taille du volume de donnees (PostgreSQL), conserve meme si l'instance est remplacee."
  type        = number
  default     = 20
}

variable "idle_minutes" {
  description = "Arret automatique de l'instance apres ce nombre de minutes sans requete."
  type        = number
  default     = 30
}

variable "snapshot_retention_days" {
  description = "Nombre de snapshots quotidiens du volume de donnees conserves."
  type        = number
  default     = 7
}

variable "vpc_cidr" {
  description = "Plage d'adresses du VPC dedie a Apex (aucun appairage : le choix n'a pas d'impact ailleurs)."
  type        = string
  default     = "10.80.0.0/24"
}

variable "docker_compose_version" {
  description = "Version du plugin docker compose installe sur l'instance."
  type        = string
  default     = "v2.40.3"
}
