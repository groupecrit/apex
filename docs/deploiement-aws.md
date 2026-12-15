# Déploiement d'Apex sur AWS

Apex est servi à l'adresse **https://apex.crit-atlas.com**, depuis le compte AWS
**groupe-crit-tooling (330328490458)**, région **Paris (eu-west-3)**. La connexion SSO CRIT
(CritAD, pool Cognito `dev-crit-atlas`) est obligatoire avant d'atteindre l'application, comme
pour `catalog.crit-atlas.com`.

Ce document décrit :

1. [l'architecture](#architecture) ;
2. [la mise en place manuelle dans la console AWS et dans GitHub](#mise-en-place-manuelle), à faire **une seule fois**, dans l'ordre ;
3. [la mise en service](#mise-en-service) ;
4. [l'exploitation au quotidien](#exploitation) (réveil, déploiement, retour arrière, journaux, sauvegardes, secrets) ;
5. [les coûts](#coûts) et [les limites connues](#limites-connues).

Tout le reste de l'infrastructure est décrit en code dans [`infra/`](../infra) (OpenTofu) et
appliqué depuis GitHub Actions : **rien d'autre ne se crée à la main**.

---

## Architecture

```
Navigateur
   │ HTTPS
   ▼
CloudFront  apex.crit-atlas.com  (certificat ACM)
   │  Lambda@Edge : connexion SSO CRIT obligatoire (Cognito dev-crit-atlas / CritAD, PKCE)
   │
   ├── /_apex/wake      → Lambda apex-wake : démarre l'instance si elle dort
   ├── /_apex/*         → bucket S3 apex-static : page « Apex démarre… »
   └── tout le reste    → instance EC2 (HTTP, port 80, en-tête secret X-Origin-Verify)
                              │
                              ▼
                 EC2 t3.medium  (VPC dédié, Elastic IP, aucun port SSH)
                 ┌──────────────────────── Docker ────────────────────────┐
                 │ caddy :80  →  app Next.js :3000  →  PostgreSQL 16 :5432 │
                 └─────────────────────────────────────────────────────────┘
                 Volume EBS « apex-data » (20 Go, chiffré) : données PostgreSQL,
                 snapshot quotidien conservé 7 jours
```

| Élément | Où | Rôle |
|---|---|---|
| Distribution CloudFront | tooling | HTTPS, SSO en bordure, page de réveil sur les erreurs 502/503/504 |
| Lambda@Edge `apex-edge-auth` | tooling, us-east-1 | Vérifie le jeton SSO ; sinon redirige vers la connexion CritAD |
| Certificat ACM `apex.crit-atlas.com` | tooling, us-east-1 | Validé par DNS dans la zone `crit-atlas.com` |
| Enregistrements `apex.crit-atlas.com` (A, AAAA, validation ACM) | **shared-services** | Seule écriture d'Apex dans la zone partagée |
| Client Cognito `apex-site` | **shared-services**, pool `dev-crit-atlas` | Connexion SSO, sans secret (PKCE) |
| VPC `apex`, instance `apex`, Elastic IP, volume `apex-data` | tooling | Application et base de données |
| Dépôt ECR `apex` | tooling | Images Docker, une par commit (tags immuables, 15 conservées) |
| Paramètres SSM `/apex/*` | tooling | Secrets de l'application (chiffrés) |
| Lambda `apex-wake` + bucket `apex-static-330328490458` | tooling | Réveil de l'instance |
| Politique DLM | tooling | Snapshots quotidiens du volume de données |
| Document SSM `apex-deploy` | tooling | Seule commande que le déploiement peut lancer sur l'instance |
| Bucket `apex-host-config-330328490458` | tooling | Fichiers de l'hôte (`deploy/`), écrits uniquement par l'`apply` |
| Limite de permissions `apex-boundary` | tooling | Plafond de tous les rôles créés par OpenTofu (créée à la main) |

**Arrêt automatique.** Toutes les 5 minutes, l'instance regarde la date de la dernière requête
reçue. Après **30 minutes sans requête**, elle s'arrête (arrêt, jamais suppression : les données
restent sur le volume EBS).

**Réveil.** Quand l'instance dort, CloudFront ne peut pas la joindre. Il affiche alors la page
« Apex démarre… », qui démarre l'instance et recharge Apex dès qu'il répond, en **2 minutes
environ**. Il suffit donc d'ouvrir https://apex.crit-atlas.com.

**Deux connexions.** On passe d'abord le SSO CRIT (devant tout le site), puis on se connecte à
son compte Apex. Brancher Apex directement sur le SSO est la prochaine étape prévue dans le
README (« Connexion unique (SSO, OpenID Connect) »).

### Pipelines GitHub Actions

| Workflow | Déclencheur | Ce qu'il fait |
|---|---|---|
| [`ci.yml`](../.github/workflows/ci.yml) | chaque PR, `main` | `prisma validate`, `tsc --noEmit`, `next build`, `npm audit` (haute et critique), build de l'image Docker, `shellcheck` |
| [`infra.yml`](../.github/workflows/infra.yml) | PR et `main` touchant `infra/` ; manuel | `tofu plan` en lecture seule, commenté sur la PR. **`apply` uniquement à la main** (environnement `infra-apply`) |
| [`deploy.yml`](../.github/workflows/deploy.yml) | `main` (hors `infra/` et docs) ; manuel | CI, image poussée dans ECR (tag = SHA), démarrage de l'instance si besoin, document SSM `apex-deploy` (migrations, redémarrage, sonde de santé) |

Aucune clé AWS n'est stockée dans GitHub : chaque workflow obtient des identifiants temporaires
par **OIDC**, pour un rôle limité à ce qu'il doit faire.

---

## Mise en place manuelle

> **À faire une seule fois, dans l'ordre.** Chaque étape indique le compte AWS concerné. Les
> politiques IAM à coller sont dans [`infra/bootstrap/`](../infra/bootstrap) : relis-les dans la
> PR avant de les créer.
>
> Rien dans ces étapes ne modifie une ressource existante : on ne fait qu'**ajouter** des
> éléments nommés `apex…`.

### Étape 1 : fournisseur OIDC GitHub (compte tooling)

Le compte tooling n'a pas encore de fournisseur d'identité GitHub.

1. Console du compte **groupe-crit-tooling**, service **IAM**, menu **Identity providers**, bouton **Add provider**.
2. **Provider type** : `OpenID Connect`.
3. **Provider URL** : `https://token.actions.githubusercontent.com`.
4. **Audience** : `sts.amazonaws.com`.
5. **Add provider**.

Vérification : la liste contient `token.actions.githubusercontent.com`, de type `OpenID Connect`.

### Étape 2 : bucket de l'état OpenTofu (compte tooling)

1. Service **S3**, région **Europe (Paris) eu-west-3**, bouton **Create bucket**.
2. **Bucket type** : General purpose. **Bucket name** : `apex-tooling-tfstate-330328490458`.
3. **Object Ownership** : ACLs disabled.
4. **Block all public access** : coché (les 4 cases).
5. **Bucket Versioning** : `Enable` (on peut ainsi revenir à un état précédent).
6. **Default encryption** : `SSE-S3`, **Bucket Key** : Enable.
7. **Create bucket**.
8. Ouvrir le bucket, onglet **Permissions**, **Bucket policy**, **Edit**. Coller [`infra/bootstrap/state-bucket-policy.json`](../infra/bootstrap/state-bucket-policy.json) (refuse tout accès sans TLS), puis **Save changes**.

### Étape 3 : limite de permissions et rôles OpenTofu (comptes tooling puis shared-services)

Il faut une limite de permissions et quatre rôles. Ceux du compte **tooling** doivent exister
avant ceux de **shared-services**, qui leur font confiance.

**Aucun de ces rôles ne reçoit de politique gérée large** (`ReadOnlyAccess`,
`PowerUserAccess`, etc.). Leurs droits sont limités aux ressources d'Apex : noms `apex-*`,
étiquette `Project=apex`, ou identifiants précis.

#### 3a. Limite de permissions `apex-boundary` (compte tooling)

Elle plafonne ce que peut faire **tout rôle créé par OpenTofu** : instance, Lambda,
sauvegardes, déploiement. Le rôle d'`apply` ne peut créer ou modifier un rôle `apex-*` que si
ce rôle porte cette limite, et il ne peut ni la modifier ni la retirer. Même un `apply` qui
tournerait mal ne peut donc pas fabriquer un rôle plus puissant qu'elle.

1. **IAM**, **Policies**, **Create policy**, onglet **JSON**. Coller [`permissions-boundary-policy.json`](../infra/bootstrap/permissions-boundary-policy.json). **Next**.
2. **Policy name** : `apex-boundary` (exactement ce nom). **Description** : `Apex - limite de permissions des roles crees par OpenTofu`. **Create policy**.

#### 3b. `apex-tofu-plan` (compte tooling)

Rôle en lecture seule, utilisé par le `plan` des PR et de `main`. Le code d'une PR pas encore
relue peut s'en servir : il ne lit donc **que la configuration des ressources d'Apex**. Il n'a
accès à aucune donnée : ni secret de l'application (seul le secret d'origine CloudFront est
lisible), ni journaux, ni objets S3 ou configuration des autres équipes.

1. **IAM**, **Roles**, **Create role**, puis **Custom trust policy**. Coller [`tooling-oidc-trust-plan.json`](../infra/bootstrap/tooling-oidc-trust-plan.json). **Next**.
2. **Permissions** : ne cocher **aucune** politique. **Next**.
3. **Role name** : `apex-tofu-plan`. **Description** : `Apex - tofu plan (lecture seule), GitHub groupecrit/apex`. **Create role**.
4. Ouvrir le rôle, onglet **Permissions**, **Add permissions**, **Create inline policy**, onglet **JSON**. Coller [`tooling-plan-policy.json`](../infra/bootstrap/tooling-plan-policy.json). **Next**, nom `apex-tofu-plan`, **Create policy**.

#### 3c. `apex-tofu-apply` (compte tooling)

Rôle d'écriture, utilisé uniquement par l'`apply` manuel. Ses droits sont répartis en trois
politiques, parce qu'une seule dépasserait la taille permise par IAM.

1. Créer trois politiques (**IAM**, **Policies**, **Create policy**, onglet **JSON**), avec exactement ces noms :

   | Policy name | Contenu à coller |
   |---|---|
   | `apex-tofu-apply-ec2` | [`tooling-apply-policy-ec2.json`](../infra/bootstrap/tooling-apply-policy-ec2.json) |
   | `apex-tofu-apply-services` | [`tooling-apply-policy-services.json`](../infra/bootstrap/tooling-apply-policy-services.json) |
   | `apex-tofu-apply-read` | [`tooling-apply-policy-read.json`](../infra/bootstrap/tooling-apply-policy-read.json) |

2. **Roles**, **Create role**, puis **Custom trust policy**. Coller [`tooling-oidc-trust-apply.json`](../infra/bootstrap/tooling-oidc-trust-apply.json) : seul l'environnement GitHub `infra-apply` peut endosser ce rôle. **Next**.
3. **Permissions** : filtrer sur `apex-tofu-apply` et cocher **uniquement** les trois politiques créées au point 1. **Next**.
4. **Role name** : `apex-tofu-apply`. **Create role**.

Ce que ces politiques autorisent :
- **EC2** : créer des ressources **seulement avec l'étiquette `Project=apex`**, et ne modifier ou supprimer que des ressources qui la portent déjà. Le rôle ne peut ni ajouter ni retirer l'étiquette `Project` d'une ressource existante : il ne peut donc pas « s'approprier » celle d'une autre équipe.
- **IAM** : uniquement les rôles `apex-*`, toujours sous la limite `apex-boundary`. Les rôles `apex-tofu-*` et la limite elle-même sont hors d'atteinte, y compris pour ce rôle.
- **Lambda, S3, ECR, journaux, SSM** : uniquement les fonctions `apex-*`, les buckets `apex-static-…` et `apex-host-config-…`, le dépôt `apex`, le secret `/apex/ORIGIN_VERIFY_SECRET` et le document `apex-deploy`. Les **secrets de l'application ne sont ni lisibles ni modifiables** par ce rôle.
- **CloudFront** : créer la distribution et ses contrôles d'accès. Ensuite, ne modifier **que ceux d'Apex** : leurs identifiants sont reportés dans les politiques après le premier `apply` (étape 7).

> Si un `apply` échoue sur `AccessDenied`, le message indique l'action et la ressource
> refusées. Ajouter **précisément** cette action, limitée aux ressources d'Apex, dans la
> politique concernée. Ne jamais rattacher une politique gérée large.

#### 3d. `apex-tofu-plan` (compte shared-services)

1. Console du compte **groupe-crit-sharedservices (288081704369)**, **IAM**, **Roles**, **Create role**, puis **Custom trust policy**. Coller [`shared-trust-plan.json`](../infra/bootstrap/shared-trust-plan.json). **Next**.
2. Ne cocher **aucune** politique gérée. **Next**.
3. **Role name** : `apex-tofu-plan`. **Create role**.
4. **Create inline policy**, onglet **JSON**. Coller [`shared-plan-policy.json`](../infra/bootstrap/shared-plan-policy.json). Nom `apex-tofu-plan`, **Create policy**.

Ce rôle ne peut que lire les zones Route 53 et le pool Cognito `dev-crit-atlas`.

#### 3e. `apex-tofu-apply` (compte shared-services)

1. **Create role**, puis **Custom trust policy**. Coller [`shared-trust-apply.json`](../infra/bootstrap/shared-trust-apply.json). **Next**, aucune politique gérée, **Next**.
2. **Role name** : `apex-tofu-apply`. **Create role**.
3. **Create inline policy**, onglet **JSON**. Coller [`shared-apply-policy.json`](../infra/bootstrap/shared-apply-policy.json). Nom `apex-tofu-apply`, **Create policy**.

Les droits d'écriture de ce rôle sont limités :
- dans Route 53, il ne peut créer ou modifier **que** `apex.crit-atlas.com` et ses sous-noms
  (validation ACM). Les autres enregistrements, dont `catalog`, `api-dev` et `tooling`, sont
  hors d'atteinte ;
- dans Cognito, il peut gérer les clients du pool `dev-crit-atlas`. IAM ne permet pas de
  restreindre ce droit à un seul client : OpenTofu ne touche qu'au client `apex-site`, et
  l'`apply` ne part que de `main`, après relecture.

### Étape 4 : secrets de l'application (compte tooling)

Les secrets sont créés à la main et **ne passent jamais par OpenTofu ni par GitHub**.

**Générer les valeurs.** Dans le compte tooling, ouvrir **CloudShell** (icône en bas à gauche de
la console) et lancer :

```bash
echo "NEXTAUTH_SECRET     : $(openssl rand -base64 48 | tr -d '\n')"
echo "JIRA_ENCRYPTION_KEY : $(openssl rand -base64 48 | tr -d '\n')"
echo "POSTGRES_PASSWORD   : $(openssl rand -hex 32)"
```

Copie chaque valeur au fur et à mesure dans le paramètre correspondant ci-dessous, puis ferme
CloudShell. Ne conserve ces valeurs nulle part ailleurs : SSM en est la seule source.

**Créer les paramètres.** Service **Systems Manager**, menu **Parameter Store**, bouton
**Create parameter**, région **eu-west-3**. Pour chaque ligne du tableau : **Tier** `Standard`,
**Type** `SecureString`, **KMS key source** `My current account`, clé `alias/aws/ssm`.

| Name | Obligatoire | Valeur |
|---|---|---|
| `/apex/NEXTAUTH_SECRET` | oui | valeur générée ci-dessus. La changer déconnecte tout le monde |
| `/apex/JIRA_ENCRYPTION_KEY` | oui | valeur générée ci-dessus |
| `/apex/POSTGRES_PASSWORD` | oui | valeur générée ci-dessus (lettres et chiffres uniquement, elle entre dans une URL) |
| `/apex/ANTHROPIC_API_KEY` | pour les imports IA | clé d'API Anthropic, à saisir **toi-même** |
| `/apex/APEX_AI_DAILY_LIMIT` | non | nombre d'analyses IA par jour (30 par défaut) |
| `/apex/JIRA_ENCRYPTION_KEY_PREVIOUS` | non | uniquement pendant un changement de clé Jira |

`/apex/ORIGIN_VERIFY_SECRET` n'est **pas** à créer : OpenTofu le génère, parce que CloudFront
doit aussi le connaître.

> ⚠️ Ne change jamais `/apex/POSTGRES_PASSWORD` après la mise en service : la base est
> initialisée avec ce mot de passe au premier démarrage. Pour le changer, il faut aussi le
> changer dans PostgreSQL (voir [Changer un secret](#changer-un-secret)).

### Étape 5 : configuration du dépôt GitHub `groupecrit/apex`

**Environnements** (Settings, Environments, New environment) :

| Environnement | Deployment branches | Utilisé par |
|---|---|---|
| `infra-apply` | **Selected branches** : `main`, avec **Required reviewers** (au moins une autre personne) | `apply` OpenTofu |
| `production` | **Selected branches** : `main` | Déploiement de l'application |

**Variables du dépôt** (Settings, Secrets and variables, Actions, onglet **Variables**,
**New repository variable**) :

| Variable | Valeur |
|---|---|
| `APEX_TOFU_PLAN_ROLE_ARN` | `arn:aws:iam::330328490458:role/apex-tofu-plan` |
| `APEX_TOFU_APPLY_ROLE_ARN` | `arn:aws:iam::330328490458:role/apex-tofu-apply` |
| `APEX_SHARED_PLAN_ROLE_ARN` | `arn:aws:iam::288081704369:role/apex-tofu-plan` |
| `APEX_SHARED_APPLY_ROLE_ARN` | `arn:aws:iam::288081704369:role/apex-tofu-apply` |

Ce ne sont que des identifiants de rôles, pas des secrets : sans le jeton OIDC du dépôt, ils ne
donnent aucun accès.

Trois autres variables (`APEX_DEPLOY_ROLE_ARN`, `APEX_INSTANCE_ID`, `APEX_ECR_REPOSITORY`)
seront renseignées après le premier `apply`, à l'étape 7.

---

## Mise en service

### Étape 6 : créer l'infrastructure

1. Merger la PR, ou lancer d'abord le `plan` depuis sa branche pour le relire.
2. GitHub, onglet **Actions**, workflow **Infra (tofu)**, **Run workflow**, branche `main`, action **`apply`**.
3. Relire le plan affiché dans le journal du job : il ne doit **créer** que des ressources (`apex…`), jamais en modifier ou en supprimer d'existantes. Comptez environ 10 à 15 minutes : la diffusion de CloudFront et de Lambda@Edge est lente.

### Étape 7 : reporter les sorties de l'apply

Le résumé du job `apply` affiche les sorties OpenTofu.

**a. Variables du dépôt GitHub.** En créer trois :

| Variable | Sortie OpenTofu |
|---|---|
| `APEX_DEPLOY_ROLE_ARN` | `github_deploy_role_arn` |
| `APEX_INSTANCE_ID` | `instance_id` |
| `APEX_ECR_REPOSITORY` | `ecr_repository_url` |

**b. Restreindre CloudFront à la distribution d'Apex** (compte tooling, **IAM**). Ces
deux politiques contiennent des identifiants factices de la forme `A_RENSEIGNER_APRES_LE_PREMIER_APPLY` :

- la politique intégrée `apex-tofu-plan` du rôle `apex-tofu-plan` ;
- la politique `apex-tofu-apply-services`.

Pour chacune, ouvrir la politique, **Edit**, onglet **JSON**, puis remplacer :

| Texte à remplacer | Par la sortie OpenTofu |
|---|---|
| `distribution/A_RENSEIGNER_APRES_LE_PREMIER_APPLY` | `distribution/` + `cloudfront_distribution_id` |
| `origin-access-control/A_RENSEIGNER_APRES_LE_PREMIER_APPLY_S3` | `origin-access-control/` + `cloudfront_oac_s3_id` |
| `origin-access-control/A_RENSEIGNER_APRES_LE_PREMIER_APPLY_WAKE` | `origin-access-control/` + `cloudfront_oac_wake_id` |

Dans `apex-tofu-apply-services`, **supprimer aussi** toute la déclaration
`CloudFrontTagOnCreateBootstrap`. Elle ne sert qu'au premier `apply` : la création d'une
distribution étiquetée exige ce droit avant que son identifiant n'existe. Ensuite,
`CloudFrontChangeApexOnly` suffit.

Enregistrer. Faire ensuite la même modification dans les fichiers de
[`infra/bootstrap/`](../infra/bootstrap), par une PR, pour que le dépôt reste fidèle à ce qui
est en place. Tant que ce n'est pas fait, le `plan` ne peut pas relire la distribution, et
l'`apply` ne peut pas la modifier : c'est voulu (échec fermé).

### Étape 8 : premier déploiement

**Actions**, workflow **Deploy**, **Run workflow**, branche `main`, champ *tag* vide. Le workflow
construit l'image, démarre l'instance et lance Apex. Comptez environ 10 minutes la première fois.

### Étape 9 : créer le premier compte, tout de suite

Ouvrir https://apex.crit-atlas.com, se connecter avec le SSO CRIT, puis aller sur `/register`
et créer le premier compte (il devient administrateur). Créer ensuite l'espace et inviter
l'équipe depuis la page **Membres**.

> Tant qu'aucun compte n'existe, toute personne qui passe le SSO CRIT peut s'inscrire comme
> premier utilisateur. Ne pas laisser l'instance vide.

---

## Exploitation

### Déployer

Chaque merge sur `main` qui touche l'application déploie automatiquement. Les changements de
`infra/`, de `deploy/` et de la documentation ne déclenchent pas de déploiement.

**Déroulement d'un déploiement sur l'instance**, conçu pour ne jamais casser la version en
service :
1. les migrations Prisma de la nouvelle version tournent dans un conteneur jetable, **avant**
   de toucher à l'application en service. Si elles échouent, le déploiement s'arrête et
   l'ancienne version continue de tourner ;
2. l'application est remplacée, puis la sonde de santé est interrogée pendant 5 minutes ;
3. si la nouvelle version ne répond pas, l'instance **revient seule à la version
   précédente** et le workflow échoue.

**Fichiers de l'hôte (`deploy/` : compose, Caddyfile, scripts, unités systemd).** Ils
s'exécutent en root sur l'instance. Ils ne sont donc **pas** livrés dans l'image Docker, que le
rôle de déploiement peut pousser librement : l'`apply` OpenTofu les publie dans le bucket
`apex-host-config-330328490458`, que ce rôle ne peut pas modifier. Une modification de
`deploy/` s'applique en deux temps :
1. `apply` OpenTofu ;
2. déploiement (ou simple redémarrage de l'instance), qui relit le bucket.

### Revenir à une version précédente

**Actions**, **Deploy**, **Run workflow**, puis saisir dans *tag* le SHA complet du commit à
remettre en ligne (une des 15 dernières images conservées dans ECR).

⚠️ Les migrations Prisma ne sont pas annulées, ni par ce retour arrière ni par le retour
automatique après un échec. Revenir avant une migration qui a supprimé ou
renommé une colonne demande une restauration de sauvegarde.

### Consulter les journaux ou ouvrir un terminal sur l'instance

Il n'y a pas de SSH. On passe par **EC2**, instance `apex`, **Connect**, onglet
**Session Manager**, **Connect**. L'instance doit être démarrée : ouvrir Apex la réveille.

```bash
sudo -i
cd /opt/apex/deploy
docker compose --env-file /opt/apex/env/compose.env ps
docker compose --env-file /opt/apex/env/compose.env logs --tail 200 app
journalctl -u apex.service -u apex-idle-stop.service --since today
cat /opt/apex/IMAGE_TAG                     # version déployée
```

### Arrêter ou démarrer l'instance à la main

**EC2**, instance `apex`, **Instance state**, **Stop instance** ou **Start instance**. On peut
aussi simplement attendre : l'instance s'arrête seule après 30 minutes sans visite, et
redémarre seule à la visite suivante.

### Volume de données absent

Si le volume `apex-data` n'est pas monté, Docker ne démarre pas et Apex non plus. C'est voulu :
PostgreSQL ne doit jamais créer une base vide sur le disque système. La page de réveil finit
par afficher « Apex ne répond pas ». Vérifier dans **EC2**, **Volumes**, que `apex-data` est
attaché à l'instance sur `/dev/sdf`, puis redémarrer l'instance.

### Sauvegardes et restauration

Un snapshot du volume `apex-data` est pris chaque jour à 02:00 UTC et conservé 7 jours
(**EC2**, **Snapshots**, étiquette `SnapshotCreator = apex-dlm`).

**À vérifier le lendemain du premier `apply`** : un snapshot existe et porte l'étiquette
`Project = apex`, et la politique DLM est à l'état `ENABLED`, pas `ERROR`
(**EC2**, **Lifecycle Manager**). La limite de permissions n'autorise l'étiquetage d'un
snapshot qu'au moment de sa création. Si DLM échouait sur `ec2:CreateTags`, il faudrait
autoriser l'étiquetage des snapshots dont la source est le volume `apex-data`
(condition `ec2:ParentVolume`).

Pour restaurer :
1. Arrêter l'instance.
2. **Snapshots**, choisir le snapshot, **Create volume from snapshot**, dans la même zone (`eu-west-3a`), type gp3, chiffré.
3. Détacher le volume `apex-data` actuel de l'instance (**Volumes**, **Detach volume**), puis attacher le nouveau sur `/dev/sdf`.
4. Démarrer l'instance.
5. Mettre à jour l'état OpenTofu pour qu'il suive le nouveau volume (`tofu import` / `tofu state rm`). Demander de l'aide avant si besoin : `prevent_destroy` protège l'ancien volume contre une suppression par erreur.

### Changer un secret

1. Modifier la valeur dans **Parameter Store** (`/apex/...`).
2. Redémarrer l'instance, ou relancer un déploiement : les secrets sont relus à chaque démarrage.

Cas particuliers :
- **`NEXTAUTH_SECRET`** : tout le monde est déconnecté.
- **`JIRA_ENCRYPTION_KEY`** : mettre d'abord l'ancienne valeur dans `/apex/JIRA_ENCRYPTION_KEY_PREVIOUS`, puis suivre la procédure de rotation du README.
- **`POSTGRES_PASSWORD`** : changer d'abord le mot de passe dans PostgreSQL depuis Session Manager (`docker compose exec db psql -U apex -c "ALTER USER apex PASSWORD '...'"`), puis dans SSM, puis redémarrer.

### Remplacer l'instance

Il faut remplacer l'instance pour passer à une nouvelle AMI ou pour appliquer un changement du
user-data. Les données ne sont pas touchées : elles sont sur le volume `apex-data`, qui est
conservé.

Procédure : lancer un `apply` avec le remplacement explicite de `aws_instance.apex` (désactiver
d'abord la protection `disable_api_termination`), puis relancer **Deploy**.

---

## Coûts

Estimation pour 4 h par jour, 5 jours par semaine (environ 97 h de fonctionnement par mois avec
les 30 minutes d'inactivité avant chaque arrêt), aux prix publics de la région Paris :

| Poste | Estimation par mois |
|---|---|
| EC2 t3.medium (environ 97 h) | ~4,6 $ |
| EBS gp3 10 Go (système) + 20 Go (données) | ~2,8 $ |
| Elastic IP (facturée 24 h sur 24, instance arrêtée comprise) | ~3,7 $ |
| Snapshots (7 jours, incrémentaux) | ~0,5 à 1 $ |
| ECR (15 images) | ~0,2 $ |
| CloudFront, Lambda@Edge, Lambda de réveil, S3, SSM | ~0 à 1 $ |
| **Total** | **~12 à 14 $ par mois** |

L'Elastic IP est nécessaire : sans elle, l'adresse de l'instance changerait à chaque
redémarrage et CloudFront ne saurait plus où la joindre. Les prix peuvent évoluer : vérifier
avec le simulateur de prix AWS.

---

## Limites connues

- **CloudFront parle à l'instance en HTTP.** Le visiteur est en HTTPS jusqu'à CloudFront.
  Ensuite, l'instance n'accepte que les serveurs CloudFront (groupe de sécurité) et l'en-tête
  secret de la distribution Apex (Caddy). Évolution possible : un certificat sur l'instance,
  validé par DNS dans la zone `tooling.crit-atlas.com`.
- **Deux connexions** (SSO CRIT, puis compte Apex), tant qu'Apex n'est pas branché sur le SSO.
- **La page « Apex démarre… » remplace aussi les erreurs 502, 503 et 504 de l'application
  elle-même.** Si Apex plante alors que l'instance tourne, la page finit par afficher « Apex ne
  répond pas ». Consulter alors les journaux.
- **Droits du rôle d'`apply`** : chaque action est limitée aux ressources d'Apex. Une
  évolution de l'infra (nouveau type de ressource) peut donc demander d'ajouter une action
  précise à une politique de l'étape 3.
- **Client Cognito** : IAM ne permet pas de limiter le rôle `apex-tofu-apply` de shared-services
  au seul client `apex-site`. Il pourrait techniquement modifier les autres clients du pool
  `dev-crit-atlas` : c'est pourquoi l'`apply` exige `main` et un relecteur.
- **Connexion SSO expirée** (8 heures) : un appel de l'application reçoit une erreur 401, et
  recharger la page suffit pour se reconnecter.
- **Un seul serveur.** Une panne de l'instance ou de sa zone de disponibilité rend Apex
  indisponible jusqu'au redémarrage. Les données sont protégées par les snapshots quotidiens.

## Désinstaller

1. Retirer `prevent_destroy` du volume de données (si les données ne servent plus) et `disable_api_termination` de l'instance, puis lancer `tofu destroy` depuis un poste avec les deux profils SSO.
2. Supprimer à la main ce qui a été créé dans les étapes 1 à 4 :
   - les rôles `apex-tofu-*` dans les deux comptes, les politiques `apex-tofu-apply-*` et la limite `apex-boundary` ;
   - le bucket d'état ;
   - les paramètres `/apex/*` ;
   - le fournisseur OIDC GitHub, **seulement s'il ne sert à rien d'autre**.

Les fonctions Lambda@Edge ne peuvent être supprimées que quelques heures après le retrait de la
distribution : relancer `destroy` si nécessaire.
