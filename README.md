# <a name="MalcolmHelm"></a>Malcolm Helm Chart

The purpose of this project is to facilitate installing [Malcolm](https://github.com/idaholab/Malcolm/), with all of its server and sensor components, across a Kubernetes cluster.

For more information on Malcolm and its features, see:

* [Malcolm documentation](https://idaholab.github.io/Malcolm/)
* [Malcolm learning tree](https://github.com/cisagov/Malcolm/wiki/Learning)
* [Malcolm training tutorial videos](https://www.youtube.com/@malcolmnetworktrafficanalysis/videos)

### <a name="TableOfContents"></a>Table of Contents

* [Installation From Helm Repository](#HelmRepoQuickstart)
    - [Container Images (staging branch)](#StagingImages)
    - [Generated Secrets](#GeneratedSecrets)
        - [OpenSearch node CA](#OpenSearchCA)
    - [Pre-generating Secrets](#PreGeneratingSecrets)
    - [MaxMind GeoIP Databases](#MaxMind)
    - [Arkime Extra Environment Variables and Volumes](#ArkimeExtras)
    - [Arkime config.ini Includes](#ArkimeIncludes)
    - [Arkime Cont3xt and Parliament](#ArkimeApps)
    - [Live Capture PCAP File Size](#PcapRotation)
    - [Zeek Extracted File Pruning](#ExtractedFilePruning)
* [Demonstration Using Vagrant](#VagrantDemo)
    - [Vagrant Quickstart (without Istio)](#VagrantQuickstart)
    - [Vagrant Quickstart (with Istio)](#VagrantQuickstartIstio)
    - [Listener NIC Setup](#NICSetup)
* [Production Cluster Requirements](#ProductionReqs)
* [Label requirements](#Labels)
* [External Elasticsearch notes](#ElasticNodes)
* [Using an external PostgreSQL server](#ExternalPostgres)
* [Storage Provisioner Options](#StorageProvisioner)
    - [Configure an NFS server](#NFSServer)
    - [Install the nfs-client on all Kubernetes nodes](#NFSClient)
    - [Install the nfs-subdir-external-provisioner](#NFSProvisioner)
    - [Test the newly installed nfs-subdir-external-provisioner](#NFSTest)
    - [Configure Malcolm-Helm to use the nfs-subdir-external-provisioner](#NFSMalcolmConfig)
* [Updating Malcolm-Helm for a New Malcolm Release](#HelmChartUpdate)
* [Deploying Malcolm-Helm on Cloud Service Providers](#CloudDeployment)
* [Using Multiple OpenSearch Nodes](#MultiOpenSeachNodes)

## <a name="HelmRepoQuickstart"></a>Installation From Helm Repository

Ensure you understand the [Production Cluster Requirements](#ProductionReqs) and [Label Requirements](#Labels) before proceeding.

* Add the repository:

```bash
$ helm repo add malcolm \
    https://raw.githubusercontent.com/idaholab/Malcolm-Helm/refs/heads/helm-repo/
"malcolm" has been added to your repositories

$ helm repo update
Hang tight while we grab the latest from your chart repositories...
...Successfully got an update from the "malcolm" chart repository
Update Complete. ⎈Happy Helming!⎈

$ helm search repo malcolm
NAME               CHART VERSION   APP VERSION DESCRIPTION                                     
malcolm/malcolm    25.11.0         25.11.0     A Helm chart for Deploying Malcolm in Kubernetes
```

* Optionally, create [`values.yaml`](./chart/values.yaml) to review and modify as necessary:

```bash
$ helm show values malcolm/malcolm > values.yaml
$ vi ./values.yaml
…
```

* Deploy the Helm chart to the cluster:

```bash
$ export MALCOLM_NAMESPACE=malcolm

$ kubectl create namespace $MALCOLM_NAMESPACE
namespace/malcolm created

$ ( command -v openssl >/dev/null 2>/dev/null && command -v htpasswd >/dev/null 2>/dev/null ) && \
    kubectl create secret generic -n $MALCOLM_NAMESPACE malcolm-auth \
        --from-literal=username="johndoe" \
        --from-literal=openssl_password="$(openssl passwd -1 'SuperSecretPassword' | tr -d '\n' | base64 | tr -d '\n')" \
        --from-literal=htpass_cred="$(htpasswd -bnB 'johndoe' 'SuperSecretPassword' | head -n1)" || \
    echo "openssl and htpasswd are needed to create password hashes" >&2
secret/malcolm-auth created

# Use `--values ./values.yaml` if it was created in the previous step.
# Specify value overrides with `--set` as needed.
# For example:
$ helm install malcolm malcolm/malcolm \
    --values ./values.yaml \
    --namespace $MALCOLM_NAMESPACE \
    --set is_production=true \
    --set auth.existingSecret=malcolm-auth \
    --set ingress.enabled=true \
    --set pcap_capture_env.pcap_iface=eth0
NAME: malcolm
LAST DEPLOYED: Wed Nov 12 14:20:18 2025
NAMESPACE: malcolm
STATUS: deployed
REVISION: 1
TEST SUITE: None
```

### <a name="StagingImages"></a>Container Images (staging branch)

On the `staging` branch, every Malcolm image defaults to the problematiq staging builds, `ghcr.io/problematiq/malcolm/<name>:staging`, through the `image.*_container_override` settings in [`values.yaml`](chart/values.yaml). These builds include features the official `ghcr.io/idaholab/malcolm` 26.12.x images don't have yet, such as [Cont3xt and Parliament](#ArkimeApps) and [Arkime config.ini includes](#ArkimeIncludes).

Because the `staging` tag is updated in place, `image.pullPolicy` is `Always`, so each pod pulls the current build when it starts. Two images that aren't Malcolm's keep their pinned versions: `secret_init.image` (`alpine/k8s`) and `maxmind.image` (`geoipupdate`). They also follow `image.pullPolicy` unless their own `pullPolicy` is set. The secret-init Job runs before every install and upgrade, so if Docker Hub may be unreachable, set `secret_init.pullPolicy: IfNotPresent`.

To use the official images instead, clear the overrides you don't want (an empty override falls back to `<image.repository>/<name>:<appVersion>`) and set `image.pullPolicy: IfNotPresent`.

### <a name="GeneratedSecrets"></a>Generated Secrets

Malcolm's internal service passwords and tokens are not templated by Helm. A `pre-install`/`pre-upgrade` hook Job ([`chart/templates/00-secret-init.yml`](chart/templates/00-secret-init.yml)) generates each one **once** and writes it to a Secret in the release namespace. On every later install or upgrade the Job keeps any value already present and only refreshes the non-secret fields from `values.yaml`. Values therefore stay stable across upgrades and GitOps reconciles, and stay consistent with data that was initialized with them (the Postgres database, NetBox, and the Arkime password hash).

These Secrets are persistent:

* They are labeled `app.kubernetes.io/managed-by=malcolm-secret-init` and annotated with `helm.sh/resource-policy: keep` and `argocd.argoproj.io/sync-options: Prune=false,Delete=false`. Neither Helm nor Argo CD deletes them, and that includes `helm uninstall`. A reinstall into the same namespace reuses the same passwords, so it can reattach to existing persistent volumes.
* If the Job can't read an existing Secret (for example, the API server is unreachable or RBAC denies the read), it fails and the hook is retried. It never treats a failed read as "missing" and generates a replacement value.

To start over with freshly generated values, delete the persistent volumes that were initialized with the old ones (Postgres in particular), delete the Secrets, and then run `helm install` or `helm upgrade` again so the Job recreates them:

```bash
kubectl -n $MALCOLM_NAMESPACE delete secret -l app.kubernetes.io/managed-by=malcolm-secret-init
```

| Secret | Key(s) | Contents | `values.yaml` override (takes precedence) |
|---|---|---|---|
| `valkey-env` | `VALKEY_PASSWORD` | Valkey AUTH password (also copied into `netbox-secret-env`) | — |
| `valkey-remotesensor-env` | `VALKEY_PASSWORD` | Valkey password for remote sensors | — |
| `netbox-secret-env` | `SECRET_KEY` | NetBox Django secret key (at least 50 characters) | — |
| `netbox-secret-env` | `SUPERUSER_PASSWORD` | NetBox `admin` user password | — |
| `netbox-secret-env` | `SUPERUSER_API_TOKEN` | NetBox `admin` API token (v1 token, 40 characters) | — |
| `postgres-env` | `POSTGRES_PASSWORD` | Postgres password (also used for the NetBox and Keycloak DB users, unless `postgres.netbox_password` or `postgres.keycloak_password` is set) | `postgres.password` |
| `arkime-secret-env` | `ARKIME_PASSWORD_SECRET` | Arkime viewer [`passwordSecret`](https://arkime.com/settings#passwordSecret) | `auth.arkime_password` |
| `arkime-secret-env` | `ARKIME_WISE_CONFIG_PIN_CODE` | Arkime WISE GUI configuration PIN | `auth.arkime_wise_pin` |
| `arkime-secret-env` | `MAXMIND_GEOIP_DB_ACCOUNT_ID`, `MAXMIND_GEOIP_DB_LICENSE_KEY` | MaxMind credentials (user-supplied, never generated) | `maxmind.account_id`, `maxmind.license_key` |
| `filescan-secret-env` | `FILESCAN_HTTP_SERVER_KEY` | Extracted-file HTTP server encryption password | `filescan_env.extracted_file_http_server_encrypt_password` |
| `nginx-session-env` | `NGINX_SESSION_SECRET` | nginx OIDC session signing secret (Keycloak auth modes only; 64 hex characters) | `keycloak.nginx_session_secret` |
| `opensearch-ca` | `ca.crt`, `ca.key` | CA that signs every OpenSearch node's transport certificate (multi-node clusters only; see [OpenSearch node CA](#OpenSearchCA)) | `opensearch.existingCASecretName` (use that Secret instead) |

Read back any generated value with, for example:

```bash
kubectl -n $MALCOLM_NAMESPACE get secret netbox-secret-env -o jsonpath='{.data.SUPERUSER_API_TOKEN}' | base64 -d
```

#### <a name="OpenSearchCA"></a>OpenSearch node CA

With `opensearch.singleNode: false`, each OpenSearch pod creates its transport certificate when it starts, and the nodes only trust each other if every certificate is signed by the same CA. Otherwise they fail with `Path does not chain with any of the trust anchors`. The Job therefore generates one CA, stores it in the `opensearch-ca` Secret, and the chart mounts it in every OpenSearch pod. To use your own CA, set `opensearch.existingCASecretName` to a Secret with `ca.crt` and `ca.key` keys, and the Job leaves it alone.

The Job never changes the CA once it exists. If the Secret has only one of the two keys, the Job fails rather than replace it.

Nodes keep the CA they started with, so after the CA first appears or changes (including when you delete it to start over), restart all OpenSearch pods together:

```bash
kubectl -n $MALCOLM_NAMESPACE delete pod -l name=opensearch
```

### <a name="PreGeneratingSecrets"></a>Pre-generating Secrets

Because the Job keeps any value already present, you can supply your own passwords and API tokens by creating the Secrets **before** running `helm install`. This lets you:

* know the NetBox API token ahead of time and hand it to other systems
* keep secrets out of `values.yaml` and Git
* create the Secrets from an external source, such as Sealed Secrets or External Secrets (see the notes below)
* reuse the passwords of an existing deployment's databases

You only need to provide the keys you care about. The Job generates any key you leave out and adds the remaining non-secret keys itself. A `values.yaml` override from the table above, if set, still takes precedence over a pre-created value, so leave those overrides empty when you pre-create the Secret.

```bash
export MALCOLM_NAMESPACE=malcolm
kubectl create namespace $MALCOLM_NAMESPACE

# Same generator the hook Job uses: N random characters from the given charset (default A-Za-z0-9)
gen() { LC_ALL=C tr -dc "${2:-A-Za-z0-9}" < /dev/urandom | head -c "$1"; }

# Valkey (the Job copies this password into netbox-secret-env as well)
kubectl -n $MALCOLM_NAMESPACE create secret generic valkey-env \
    --from-literal=VALKEY_PASSWORD="$(gen 25)"
kubectl -n $MALCOLM_NAMESPACE create secret generic valkey-remotesensor-env \
    --from-literal=VALKEY_PASSWORD="$(gen 25)"

# NetBox: Django secret key, admin password and admin API token
kubectl -n $MALCOLM_NAMESPACE create secret generic netbox-secret-env \
    --from-literal=SECRET_KEY="$(gen 50)" \
    --from-literal=SUPERUSER_PASSWORD="$(gen 25)" \
    --from-literal=SUPERUSER_API_TOKEN="$(gen 40)"

# Postgres (shared by the NetBox and Keycloak database users)
kubectl -n $MALCOLM_NAMESPACE create secret generic postgres-env \
    --from-literal=POSTGRES_PASSWORD="$(gen 32)"

# Arkime cluster password secret, WISE GUI PIN and (optionally) MaxMind credentials
kubectl -n $MALCOLM_NAMESPACE create secret generic arkime-secret-env \
    --from-literal=ARKIME_PASSWORD_SECRET="$(gen 32)" \
    --from-literal=ARKIME_WISE_CONFIG_PIN_CODE="$(gen 8 'a-z0-9')" \
    --from-literal=MAXMIND_GEOIP_DB_ACCOUNT_ID="123456" \
    --from-literal=MAXMIND_GEOIP_DB_LICENSE_KEY="your-maxmind-license-key"

# Extracted-file HTTP server encryption password
kubectl -n $MALCOLM_NAMESPACE create secret generic filescan-secret-env \
    --from-literal=FILESCAN_HTTP_SERVER_KEY="$(gen 14)"

# Only for auth.mode=keycloak or keycloak_remote
kubectl -n $MALCOLM_NAMESPACE create secret generic nginx-session-env \
    --from-literal=NGINX_SESSION_SECRET="$(openssl rand -hex 32)"
```

Notes:

* Pre-generated values are only picked up if the Secret exists **before** the hook Job first runs. After a value has been generated and used to initialize a database (Postgres, NetBox), changing it in the Secret won't change the password inside that database.
* Separate passwords for the NetBox and Keycloak database users can only be set with `postgres.netbox_password` and `postgres.keycloak_password` (see [Using an external PostgreSQL server](#ExternalPostgres)). The Job overwrites `POSTGRES_NETBOX_PASSWORD` and `POSTGRES_KEYCLOAK_PASSWORD` in a pre-created `postgres-env` Secret.
* `SUPERUSER_API_TOKEN` is created in NetBox as a v1 token and should be 40 characters long. Send it to the NetBox API as `Authorization: Token <token>`.
* If you're using a GitOps tool, the Secrets must exist before the chart's first sync. The hook Job runs in Argo CD's PreSync phase, before any sync wave, so create the Secrets outside the chart's Application or in a separate Application that syncs first.
* Whatever creates the Secrets should create them once and then leave them alone. The Job adds keys to the same Secrets, and the pods need those keys. A tool that keeps resetting a Secret to its own definition can remove them.
* Tokens for **external** services, such as `netbox.netbox_remote_token` and `logstash.otkb.token`, aren't generated. They're always taken from `values.yaml`.

### <a name="MaxMind"></a>MaxMind GeoIP Databases

By default, each Arkime container downloads the MaxMind GeoLite2 databases itself at startup, using the credentials in `maxmind.account_id`/`maxmind.license_key` or `maxmind.alternate_url`. To download them once per cluster instead, set `maxmind.enabled: true`. The chart then deploys:

* a `maxmind-deployment` running MaxMind's official [`geoipupdate`](https://github.com/maxmind/geoipupdate/blob/main/doc/docker.md) container, which refreshes the databases every `maxmind.frequency` hours
* a `ReadWriteMany` PersistentVolumeClaim, `maxmind-claim` (or the claim named in `maxmind.storage.existingClaim`), that holds the databases

Every Arkime container (the offline `arkime-deployment` and the `arkime-live-daemonset`) mounts that volume read-only at `maxmind.arkime_mount_path`. Arkime's `geoLite2ASN` and `geoLite2Country` settings are pointed at it through `ARKIME__<setting>` environment variables, which require Arkime 5.6 or later. The per-pod startup download is turned off.

```yaml
maxmind:
  enabled: true
  account_id: "123456"          # or pre-create arkime-secret-env, see above
  license_key: "xxxxxxxxxxxx"
  edition_ids: "GeoLite2-ASN GeoLite2-Country GeoLite2-City"
  frequency: "72"
  storage:
    size: 1Gi
    classNameOverride: ""       # must support ReadWriteMany; defaults to storage_class_name
```

`maxmind.enabled` requires a MaxMind account ID and license key, because `maxmind.alternate_url` only applies to Arkime's own per-pod download. When `enable_network_policies` is true, the chart also adds a NetworkPolicy that allows the updater egress on TCP 443.

Arkime looks for the databases when a capture process starts, and afterward reloads them whenever they're updated. The first time you enable this, live capture may start before the first download finishes, in which case it runs without GeoIP data. Once the databases are there, restart it:

```bash
# Look for a successful download, then restart live capture
kubectl -n $MALCOLM_NAMESPACE logs deployment/maxmind-deployment
kubectl -n $MALCOLM_NAMESPACE rollout restart daemonset/arkime-live-daemonset
```

Uploaded PCAP files don't need this, because a new capture process handles each one.

### <a name="ArkimeExtras"></a>Arkime Extra Environment Variables and Volumes

You can add standard Kubernetes `EnvVar`, `Volume` and `VolumeMount` entries to the Arkime containers:

* `arkime_env.extraEnv` / `extraVolumes` / `extraVolumeMounts` apply to every Arkime capture and viewer container, both offline and live. They don't apply to [Cont3xt and Parliament](#ArkimeApps), which have their own.
* `arkime_offline.*` applies only to the offline/upload `arkime-deployment`.
* `arkime_live.*` applies only to the live-capture `arkime-live-daemonset`.

The shared entries come first, followed by the per-workload ones. `extraEnv` entries are placed after the variables the chart sets, so an entry with the same name overrides the chart's value. Since Arkime reads any `config.ini` setting from `ARKIME__<setting>` (for the `[default]` section) or `ARKIME_<section>__<setting>` environment variables, `extraEnv` is also an easy way to tune Arkime settings that the chart doesn't expose.

```yaml
arkime_env:
  extraEnv:
    - name: ARKIME__maxFileSizeG
      value: "8"
  extraVolumes:
    - name: my-wise-data
      configMap:
        name: my-wise-data
  extraVolumeMounts:
    - name: my-wise-data
      mountPath: /opt/arkime/etc/my-wise-data
      readOnly: true
```

### <a name="ArkimeIncludes"></a>Arkime config.ini Includes

For more than a few settings, or for whole `config.ini` sections, you can give Arkime extra configuration files with `arkime_env.includes`. Arkime merges them into the `config.ini` Malcolm generates through its [`includes`](https://arkime.com/settings#includes) setting. The chart mounts them in every Arkime capture and viewer container, offline and live. Cont3xt and Parliament don't use `config.ini`.

The merge works key by key, in both capture and viewer:

* **New settings and sections are added.** A setting `config.ini` doesn't have, or a whole section it doesn't have, is simply appended. Keys added to a section Malcolm already has, such as `[custom-fields]`, sit alongside Malcolm's.
* **A key `config.ini` already has is replaced.** Only that key changes, and the rest of the section stays as Malcolm generated it.
* **List values are replaced whole.** A setting like `plugins=` takes the included value as is, so to add a plugin, repeat Malcolm's list and add yours.

This needs an Arkime image that supports the `ARKIME_INCLUDES` variable, such as the problematiq [staging builds](#StagingImages) this branch uses by default. The official `ghcr.io/idaholab/malcolm` 26.12.x images ignore it.

To have the chart create the ConfigMap (named `arkime-includes`), put the files in `files`. Every file is included, in alphabetical order of file name, and the Arkime pods restart when their contents change:

```yaml
arkime_env:
  includes:
    enabled: true
    files:
      custom.ini: |
        [default]
        # Malcolm's config.ini sets this, so it's replaced
        maxFileSizeG=8
        # Malcolm's config.ini doesn't set this, so it's added
        parseSMTPHeaderAll=true
```

Left as is, `files` holds one placeholder `custom.ini` with an empty `[default]` section.

To use a ConfigMap you create yourself, give its name and list the keys (file names) to include, in order. If more than one file sets the same key, the last one wins:

```bash
kubectl -n $MALCOLM_NAMESPACE create configmap my-arkime-includes --from-file=custom.ini
```

```yaml
arkime_env:
  includes:
    enabled: true
    existingConfigMap: my-arkime-includes
    keys:
      - custom.ini
```

Arkime won't start if a listed file is missing from the ConfigMap. The chart can't see changes to a ConfigMap you manage, so restart Arkime after editing it:

```bash
kubectl -n $MALCOLM_NAMESPACE rollout restart deployment/arkime-deployment
```

```bash
kubectl -n $MALCOLM_NAMESPACE rollout restart daemonset/arkime-live-daemonset
```

The files are mounted at `/opt/arkime/etc/includes`, which you can change with `arkime_env.includes.mountPath`. Settings passed as `ARKIME__<setting>` environment variables still apply as well.

### <a name="ArkimeApps"></a>Arkime Cont3xt and Parliament

The chart can also deploy two more Arkime tools. Both are off by default:

* [Cont3xt](https://arkime.com/cont3xt) gathers context about indicators (IPs, domains, URLs, hashes, ...) from configured integrations. Each user sets their own integration API keys on the Cont3xt **Settings** page. It's served at `https://<malcolm>/cont3xt/`.
* [Parliament](https://arkime.com/parliament) monitors the health and status of Arkime clusters. It's served at `https://<malcolm>/parliament/`.

```yaml
cont3xt:
  enabled: true
parliament:
  enabled: true
```

Each runs as its own Deployment from the Malcolm Arkime image, started with the argument `cont3xt` or `parliament` instead of running capture, viewer and WISE. At startup they generate their configuration so that they:

* share Arkime's users database in OpenSearch, and its `passwordSecret` from `arkime-secret-env`
* sit behind Malcolm authentication through nginx-proxy, using header auth
* give their admin functions to users with `auth.role_admin` or `auth.role_arkime_admin`, or with the app's own admin role (see below)

#### Cont3xt and Parliament Keycloak roles

With `auth.mode` set to `keycloak` or `keycloak_remote` and `auth.role_based_access: "true"`, each app has its own realm roles:

| Value | Default realm role | Grants |
| --- | --- | --- |
| `auth.role_cont3xt_access` | `cont3xt_access` | Cont3xt, as Arkime's `cont3xtUser` |
| `auth.role_cont3xt_admin` | `cont3xt_admin` | Cont3xt, as `cont3xtAdmin` |
| `auth.role_parliament_access` | `parliament_access` | Parliament, as `parliamentUser` |
| `auth.role_parliament_admin` | `parliament_admin` | Parliament, as `parliamentAdmin`, which can create and change groups and clusters |

`auth.role_admin` and `auth.role_arkime_admin` open both apps as admin. No other role opens them: users with only `read_access`, `read_write_access` or an `arkime_…` role can still use Arkime, but nginx-proxy returns 403 Forbidden for `/cont3xt/` and `/parliament/`. Assign the new roles to anyone who should keep using these apps.

The embedded Keycloak (`auth.mode: keycloak`) creates realm roles for these names when it starts. With `keycloak_remote`, create them in your realm yourself. After changing the role values, restart Keycloak, nginx-proxy, Arkime, Cont3xt and Parliament, since they read the names only at startup. These roles need nginx-proxy and Arkime images built with support for them. Older images ignore the new values and keep the previous behavior, where any Arkime role opens both apps (Keycloak still creates the realm roles).

Each one waits until the main Arkime container has initialized the users index. nginx-proxy exposes `/cont3xt/` and `/parliament/` only if the matching Service exists when it starts. The chart therefore creates each Service only while its app is enabled, and restarts nginx-proxy when you turn either app on or off. If a disabled app's route is still there afterward (it returns a 502 error), restart nginx-proxy again: `kubectl -n $MALCOLM_NAMESPACE rollout restart deployment/nginx-proxy-deployment`.

Each section also accepts `image`, `resources`, `nodeSelector`, `tolerations`, `extraEnv`, `extraVolumes` and `extraVolumeMounts`. `image` defaults to the Arkime image.

Cont3xt integrations send the indicators you look up to third-party services, so consider that before using them on sensitive or isolated networks. When `enable_network_policies` is true, the chart adds a NetworkPolicy that allows Cont3xt egress on TCP 443 (HTTPS) and TCP 43 (Whois), which covers the public integrations. For integrations that query your own servers on other ports (such as Elasticsearch, Redis or ClickHouse), add a NetworkPolicy that allows egress from pods labeled `name: cont3xt-deployment`.

Parliament starts with no clusters. To monitor this Malcolm instance, turn on edit mode, create a group, and add a cluster to it with these settings:

* **URL:** the address people use to reach Arkime, such as `https://<malcolm>/arkime`
* **Local URL:** `http://arkime:8005/arkime`

Clusters are stored in OpenSearch, but Parliament's issues file is in `/opt/arkime/parliamentdata`, which is lost with the pod unless you mount a volume there with `parliament.extraVolumes` and `parliament.extraVolumeMounts`.

#### Cont3xt and Parliament configuration files

Cont3xt and Parliament don't read Arkime's `config.ini`. When the pod starts, the Arkime image generates each app's own file, `/opt/arkime/etc/cont3xt.ini` or `/opt/arkime/etc/parliament.ini`. It holds the port, the OpenSearch database and its credentials, `passwordSecret`, header authentication and role mappings, plus `webBasePath` for Cont3xt and the issues file location for Parliament.

For your own settings, `cont3xt.config` and `parliament.config` each add a second file from a ConfigMap. The chart mounts it at `/opt/arkime/etc/<app>-config` and points Arkime's [`includes`](https://arkime.com/settings#includes) setting at it, through the `ARKIME_cont3xt__includes` or `ARKIME_parliament__includes` variable. The app merges it in key by key, the same way as the [Arkime config.ini includes](#ArkimeIncludes): settings and sections the generated file doesn't have are added, and same-named keys are replaced. Keep secrets, such as Cont3xt integration API keys, out of it, since it's a ConfigMap.

This is on by default for each app you enable. The chart creates a `cont3xt-config` or `parliament-config` ConfigMap with a placeholder `[cont3xt]` or `[parliament]` section, and restarts the app when its content changes. Add your settings to `content`:

```yaml
cont3xt:
  config:
    content: |
      [cont3xt]
      debug=1
parliament:
  config:
    content: |
      [parliament]
      debug=1
```

To use a ConfigMap you create yourself, give its name and the key that holds the file. The app won't start if that key is missing, and you need to restart it after editing the ConfigMap. For Parliament:

```bash
kubectl -n $MALCOLM_NAMESPACE create configmap my-parliament-config --from-file=parliament.ini
```

```yaml
parliament:
  config:
    existingConfigMap: my-parliament-config
    key: parliament.ini
```

```bash
kubectl -n $MALCOLM_NAMESPACE rollout restart deployment/parliament-deployment
```

Cont3xt works the same way, with `cont3xt.config`, a `cont3xt.ini` key and `deployment/cont3xt-deployment`.

Set `cont3xt.config.enabled: false` or `parliament.config.enabled: false` to use only the generated file. See Arkime's [Cont3xt](https://arkime.com/settings#cont3xt) and [Parliament](https://arkime.com/settings#parliament) settings for what each app accepts.

> **Image requirement:** Cont3xt and Parliament need Arkime and nginx-proxy images that include them, such as the problematiq [staging builds](#StagingImages) this branch uses by default. The official `ghcr.io/idaholab/malcolm` 26.12.x images do **not** include them, and with those images the pods fail to start. If you switch to official images, keep `image.arkime_container_override` (or set `cont3xt.image` and `parliament.image`) and `image.nginx_container_override` pointed at images with this support.

### <a name="PcapRotation"></a>Live Capture PCAP File Size

Live capture writes PCAP files and closes each one for processing when it reaches a size limit or a time limit, whichever comes first. Both are set under `pcap_capture_env`, and both apply to live Arkime capture and to tcpdump/netsniff-ng in the `pcap-capture` pod:

```yaml
pcap_capture_env:
  # Size limit, in gigabytes (decimals allowed, minimum 1)
  pcap_rotate_gigabytes: 20
  # Time limit, in minutes
  pcap_rotate_minutes: 10
```

Values below 1 GB stop the install with an error, because very small files fill the capture nodes. The older `pcap_rotate_megabytes` setting, in megabytes, still works and takes precedence if set, with the same 1 GB (1024) minimum. A leftover small value such as `4` (4 MB, not 4 GB) now fails rather than producing tiny files. Replace it with `pcap_rotate_gigabytes`.

The setting reaches the capture containers through a ConfigMap, so restart them after changing it. Restart whichever of these you run:

```bash
kubectl -n $MALCOLM_NAMESPACE rollout restart daemonset/arkime-live-daemonset
```

```bash
kubectl -n $MALCOLM_NAMESPACE rollout restart daemonset/pcap-capture-deployment
```

### <a name="ExtractedFilePruning"></a>Zeek Extracted File Pruning

Zeek writes the files it extracts from traffic to the `zeek-claim` PVC. Every `extracted_file_prune_interval_seconds` (300 by default), the `filescan` pod deletes the oldest of them once any trigger is reached, until usage is back under it. It skips anything under a `spool` directory, which is where live Zeek writes files it's still working on. The settings are under `filescan_env.development` and `filescan_env.production`:

```yaml
filescan_env:
  production:
    # Total size of the extracted files. "auto" is half of storage.production.zeek_claim.size.
    extracted_file_prune_threshold_max_size: auto
    # Usage of the whole volume, in percent, as reported by df (0 = off)
    extracted_file_prune_threshold_total_disk_usage_percent: 0
    extracted_file_prune_interval_seconds: 300
```

* **`auto`** (the default) prunes at half of the `zeek-claim` size, leaving the rest for Zeek logs and uploads: 13 GB of the 25 Gi development claim, and 26 GB of the 50 Gi production claim.
* Otherwise, give a whole number of gigabytes (such as `20`) or a size such as `20G`, `500M`, `1T` or `50Gi`. The chart rounds it down to whole gigabytes, with a minimum of 1, and a value it can't read stops the install. `0` turns the size trigger off.
* The percent trigger is off by default. Some ReadWriteMany storage, such as NFS, reports the whole server's disk to `df` rather than the PVC, so check what `df` shows in the `filescan` pod before relying on it.

Pruning only removes extracted files. Zeek logs and uploads on the same PVC are not affected.

After changing these settings, restart `filescan` to apply them:

```bash
kubectl -n $MALCOLM_NAMESPACE rollout restart deployment/filescan-deployment
```

### <a name="FileCountLimits"></a>File Count Limits

When a Zeek or Suricata pod starts, it checks the ownership of every file on its volume. On network storage, hundreds of thousands of small files can make that take many minutes, long before they fill the volume. Three settings cap the number of files. All are `0` (no limit) by default:

```yaml
filebeat:
  # Zeek log files and archives in zeek-logs processed/ and live/logs/
  log_cleanup_max_zeek_files: 50000
  # Suricata log files
  log_cleanup_max_suricata_files: 20000
filescan_env:
  production:
    # Zeek-extracted files
    extracted_file_prune_threshold_max_files: 100000
```

* **Zeek and Suricata logs:** filebeat's cleanup runs every minute. It first deletes logs older than `log_cleanup_minutes` and archives older than `zip_cleanup_minutes`, as before. If more files remain than the limit, it then deletes the oldest until it's back at the limit. It never deletes a file filebeat is still reading, or one modified in the last 5 minutes. Set the limit well above the number of files you normally have, since logs deleted this way are only safe once they've been indexed.
* **Extracted files:** the `filescan` pod checks this limit with the size and percent triggers above, every `extracted_file_prune_interval_seconds`. Files under a `spool` directory aren't counted or deleted.

The log limits apply separately in the offline filebeat pod and in each live capture node's filebeat pod. These settings need Malcolm filebeat and filescan images that support them, and older images ignore them. After changing them, restart filebeat and filescan:

```bash
kubectl -n $MALCOLM_NAMESPACE rollout restart deployment/filebeat-offline-deployment deployment/filescan-deployment
```

With live capture enabled, also restart the live filebeat pods:

```bash
kubectl -n $MALCOLM_NAMESPACE rollout restart daemonset/filebeat-daemonset
```

## <a name="VagrantDemo"></a>Demonstration Using Vagrant

For the purposes of demonstration, this repository contains a Vagrantfile for quick creation of a virtualized single-node Kubernetes installation with the Malcolm Helm chart installed.

It is [required](https://idaholab.github.io/Malcolm/docs/system-requirements.html#SystemRequirements) that the host system has at least 8 CPU cores, 16 GB of RAM and as much available storage as necessary for the amount of PCAP retention desired (at least 100GB). The virtual machine's resources and other configuration options can be overriden via the following environment variables:

* `VAGRANT_SETUP_CHOICE` - `use_istio` to use the Istio service mesh, otherwise the RKE2 ingress is used
* `VAGRANT_BOX` - the base VM image for Vagrant to use (default `bento/debian-13`)
* `VAGRANT_CPUS` - the number of CPU cores for the virtual machine (default `8`)
* `VAGRANT_MEMORY` - the megabytes of RAM for the virtual machine (default `24576`)
* `VAGRANT_DISK_SIZE` - the maximum size of the virtual machine's storage (default `400GB`)
* `VAGRANT_NAME` - the name of the virtual machine (default `Malcolm-Helm`)
* `VAGRANT_GUI` - set to `true` to open the virtual machine manager's user interface (default `true`)
* `VAGRANT_SSD` - set to `true` to mark the virtual machine's storage as nonrotational (default `true`)
* `VAGRANT_NIC` - the name of the NIC as visible to the virtual machine's operating system (default `enp0s8`)
* `MALCOLM_NAMESPACE` - the Kubernetes namespace to create (default `malcolm`)
* `MALCOLM_USERNAME` - the username to use for Malcolm authentication for HTTP basic auth (default `malcolm`)
* `MALCOLM_PASSWORD` - the password to use for Malcolm authentication for HTTP basic auth (default `malcolm`)

The credentials from the `MALCOLM_USERNAME` and `MALCOLM_PASSWORD` variables are stored in a Kubernetes secret created thusly:

```bash
kubectl create secret generic -n malcolm malcolm-auth \
    --from-literal=username="johndoe" \
    --from-literal=openssl_password="$(openssl passwd -1 'SuperSecretPassword' | tr -d '\n' | base64 | tr -d '\n')" \
    --from-literal=htpass_cred="$(htpasswd -bnB 'johndoe' 'SuperSecretPassword' | head -n1)"
```

which is then indicated to the `helm install` command with `--set auth.existingSecret=malcolm-auth`.

### <a name="VagrantQuickstart"></a>Vagrant Quickstart (without Istio)

1. [Download](https://www.virtualbox.org/wiki/Downloads) and install VirtualBox (virt-manager or VMware are also options)
2. [Download](https://developer.hashicorp.com/vagrant/downloads) and install Vagrant
3. Install required Vagrant plugins:
    * `vagrant plugin install vagrant-disksize`
    * `vagrant plugin install vagrant-reload`
4. `cd /path/to/Malcolm-Helm`
5. `vagrant up`
6. Wait for installation to complete (signaled by the "You may now ssh to your kubernetes cluster..." message)
7. Open a web browser and navigate to `https://localhost:8443` to display the Malcolm landing page.
    * The default username/password is `malcolm`/`malcolm`, although it is preferred that users set their own credentials in the `MALCOLM_USERNAME` and `MALCOLM_PASSWORD` environment variables as described [above](VagrantDemo)
    * It may take several minutes for all Malcolm's services to become available.
8. If desired, SSH into the VM with `ssh -p 2222 vagrant@localhost` and the password `vagrant`

### <a name="VagrantQuickstartIstio"></a>Vagrant Quickstart (with Istio)

To configure Kubernetes to use the Istio service mesh instead of using RKE2 ingress, follow the **Vagrant Quickstart** steps with the following adjustments:

* Run `VAGRANT_SETUP_CHOICE=use_istio vagrant up` (rather than `vagrant up`) to bring up the virtual machine
* With elevated privileges, edit the system `hosts` file (`/etc/hosts` for Linux, `C:\Windows\System32\drivers\etc\hosts` for Windows) and add:
    - `127.0.0.1 localhost malcolm.vp.bigbang.dev`
* Malcolm will be accessible at `https://malcolm.vp.bigbang.dev:8443`
    - If prompted with "Your connection is not private", either add the self-signed certificates to the browser's trusted store or, if using Chrome, click anywhere on the error page and type `thisisunsafe`.

### <a name="NICSetup"></a>Listener NIC Setup

For the Malcolm-Helm VM to be able to inspect network traffic on its virtual NIC it must be set to "promiscuous mode." Steps for doing this varies depending on the virtualization platform, but for VirtualBox:

1. Open VirtualBox
2. Right click the Malcolm-Helm VM and select **Settings**
3. Select **Network** from the menu on the left
4. Select the `Adapter 2` tab
5. Change **Attached** to `Bridged Adapter`
6. Select the **Advanced** drop down
7. Ensure promiscuous mode is set to `Allow all` 
8. Verify promiscuous mode is enabled
    * SSH into the VM with `ssh -p 2222 vagrant@localhost` and the password `vagrant`
    * run `tcpdump -i enp0s8` (or whatever the VM's NIC is) to ensure traffic is seen on the interface

## <a name="ProductionReqs"></a>Production Cluster Requirements

For larger-scale production environments, the following requirements should be satisfied prior to installing the Helm chart. Other configurations may work but have not been tested.

* Kubernetes RKE2 installation (`v1.24.10+rke2r1` has been tested)
* Storage class that is capable of handling `ReadWriteMany` volumes across all Kubernetes nodes (e.g., Longhorn) 
* Storage class that is built for local / fast storage for the statefulsets
  * TODO: still need to convert OpenSearch to statefulset as well as postgreSQL for NetBox
* [Istio service mesh](https://istio.io/latest/docs/setup/getting-started)

### <a name="Labels"></a>Label requirements

All primary server nodes should be labeled with `kubectl label nodes <node-name> cnaps.io/node-type=Tier-1`. Failure to do so will result in certain services (e.g., Logstash) not being provisioned.

All sensor nodes should be labeled with one or more of the following:

* `kubectl label nodes <node-name> cnaps.io/arkime-capture=true` 
* `kubectl label nodes <node-name> cnaps.io/suricata-capture=true` 
* `kubectl label nodes <node-name> cnaps.io/zeek-capture=true`
* `kubectl label nodes <node-name> cnaps.io/zeek-remote-capture=true`

Failure to add any of these labels will result in traffic capture pods not being provisioned on those nodes.

The [Vagrant demonstration](#VagrantDemo) above handles and applies all these labels automatically.

## <a name="ElasticNodes"></a>External Elasticsearch notes

Elasticsearch requires TLS termination in order for it to support Single Sign On (SSO) functionality. The values file was updated to give the user of this Helm chart the ability to copy the certificate file from a different namespace into Malcolm namespace for usage.

Furthermore, the Kibana interface (specified via `dashboards_url`) is still expected to remain unencrypted when using Istio service mesh.

## <a name="ExternalPostgres"></a>Using an external PostgreSQL server

By default the chart runs PostgreSQL inside the cluster for NetBox and Keycloak. To use an externally managed server instead, set `postgres.enabled` to `false` and point the chart at that server. Have the server's administrator create the databases and login roles first, as described in Malcolm's [Using an external PostgreSQL server](https://idaholab.github.io/Malcolm/docs/external-postgresql.html) documentation. The server must be compatible with the `pg_dump` in the NetBox image, which Malcolm uses for NetBox backups.

If the connection should be verified with TLS (recommended), publish the CA that signed the server's certificate in a ConfigMap in the Malcolm namespace. The chart's default `ca_trust_configmap_name` (`var-local-catrust`) is an empty placeholder, so create your own and point the chart at it. Its contents are copied to `/var/local/ca-trust` in the containers and added to their trust stores.

```bash
kubectl create configmap malcolm-ca-trust -n malcolm \
  --from-file=postgres-ca.crt=/path/to/postgres-ca.crt
```

Then set these values (shown with example names):

```yaml
ca_trust_configmap_name: malcolm-ca-trust

postgres:
  enabled: false
  host: "postgres.example.org"
  port: 5432
  netbox_db_name: "malcolm_netbox"
  keycloak_db_name: "malcolm_keycloak"
  netbox_user: "malcolm_netbox"
  keycloak_user: "malcolm_keycloak"
  netbox_password: "<password for malcolm_netbox>"
  keycloak_password: "<password for malcolm_keycloak>"
  sslmode: "verify-full"
  sslrootcert: "/var/local/ca-trust/postgres-ca.crt"

keycloak:
  kc_db_url_properties: "?sslmode=verify-full&sslrootcert=/var/local/ca-trust/postgres-ca.crt"
```

The `postgres.sslmode` and `postgres.sslrootcert` values are libpq settings used by NetBox, readiness checks and backup/restore. Keycloak connects with JDBC and doesn't read them, so when `auth.mode` is `keycloak` give it the matching settings in `keycloak.kc_db_url_properties`. With `verify-full`, the server certificate's subject alternative names must match `postgres.host`; if you connect by IP address, the certificate needs an IP entry. The default `sslmode` is `prefer`, which encrypts when the server offers TLS but doesn't verify the server's identity.

If `netbox_password` or `keycloak_password` is blank, that role uses `postgres.password` (or the password the chart generates). The chart's secret-initialization Job writes these values into the `postgres-env` Secret and keeps that Secret across upgrades and reinstalls, refreshing the host, port, user and TLS fields from your values each time. The passwords are passed to that Job in its spec, so restrict access to your values files and to Jobs in the Malcolm namespace accordingly.

Switching an existing deployment from the in-cluster server to an external one, or between external servers, doesn't copy any data. Move the NetBox and Keycloak databases yourself (for example with `pg_dump` and `pg_restore`) before changing these values.

## <a name="StorageProvisioner"></a>Storage Provisioner Options

Malcolm-Helm's `chart/values.yaml` file doesn't specify a storage class (storage_class_name: "") which allows Kubernetes to choose the cluster's default StorageClass object. You can determine your cluster's default StorageClass with:

```bash
kubectl get storageclass
```

You should see a list of installed storage classes and, potentially, one or more marked "default"

>$ kubectl get storageclass    
>NAME                   PROVISIONER    
>local-path (default)   rancher.io/local-path    
>nfs-client             cluster.local/nfs-subdir-external-provisioner    

Change your cluster's default StorageClass object by removing the "is-default-class" annotation from any existing defaults:

```bash
kubectl patch storageclass local-path -p '{"metadata": {"annotations":{"storageclass.kubernetes.io/is-default-class":"false"}}}'
```

Then add that annotation to the StorageClass you want as the new default:

```bash
kubectl patch storageclass nfs-client -p '{"metadata": {"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
```

Now your cluster should show the StorageClass with the newly added annotation as the default

>$ kubectl get storageclass    
>NAME                   PROVISIONER    
>local-path             rancher.io/local-path    
>nfs-client (default)   cluster.local/nfs-subdir-external-provisioner   

Note: Multiple StorageClasses may be marked as default. Multiple defaults will cause a PersistentVolumeClaim to be created using the most recently created default StorageClass <sup>[1](https://kubernetes.io/docs/tasks/administer-cluster/change-default-storage-class/)</sup>

As stated [above](#ProductionReqs), any storage provider that supports the `ReadWriteMany` access mode may be employed for Malcolm-Helm. This section provides an example of how to configure the [nfs-subdir-external-provisioner](https://github.com/kubernetes-sigs/nfs-subdir-external-provisioner) for enviroments with an NFS server available.

### <a name="NFSServer"></a>Configure an NFS server

[nfs-subdir-external-provisioner](https://github.com/kubernetes-sigs/nfs-subdir-external-provisioner) relies on an external NFS server to provide Kubernetes PersistentVolumes. The first step is to install an NFS server where the Kuberentes cluster can access the NFS shared volumes. For Debian-based systems (including Ubuntu) [this page](https://documentation.ubuntu.com/server/how-to/networking/install-nfs/index.html) details steps to install an NFS server with `apt`:

```bash
sudo apt install nfs-kernel-server
sudo systemctl start nfs-kernel-server.service
```

With the NFS service installed and running, a directory must be exported for use by the Kubernetes provisioner. In this example a directory is exported for the nfs-subdir-provisioner by first creating a folder structure on the server's local filesystem, then add that path to `/etc/exports` on the NFS server. To verify everything works properly, this example will start with fully open directory permissions.

```bash
sudo mkdir -p /exports/malcolm/nfs-subdir-provisioner
sudo chown nobody:nogroup /exports
sudo chmod -R 777 /exports/malcolm/nfs-subdir-provisioner/
```

Add a new line to the NFS server's `/etc/exports` with the base path of our newly created `/exports` directory and an optional network subnet filter. In the following example NFS access is limited to IP addresses within the `10.0.0.0/16` subnet. This can also be replaced with an asterisk `*` symbol to disable subnet filtering.

```
/exports 10.0.0.0/255.255.0.0(rw,sync,insecure,no_root_squash,no_subtree_check,crossmnt)
```

Finally, apply the NFS configuration changes with the `exportfs` command:

```bash
$ sudo exportfs -av
exporting 10.0.0.0/255.255.0.0:/exports
```

Verify the exported directory by querying the NFS server with `showmount`.

```bash
$ usr/sbin/showmount -e nfsserver.example.org
Export list for nfsserver.example.org:
/exports 10.0.0.0/255.255.0.0
```

Make note of the NFS server's IP address or DNS name and the exported path for use in the next steps.

### <a name="NFSClient"></a>Install the nfs-client on all Kubernetes nodes

Since the Kubernetes pods will be making use of the NFS server export and the pods may run on any Kubernetes node, the NFS client must be installed on each node. Connect to each machine and run the following commands:

```bash
sudo apt update
sudo apt install nfs-common -y
```

### <a name="NFSProvisioner"></a>Install the nfs-subdir-external-provisioner

The [nfs-subdir-exeternal-provisioner](https://github.com/kubernetes-sigs/nfs-subdir-external-provisioner) can be installed via [via Helm](https://github.com/kubernetes-sigs/nfs-subdir-external-provisioner?tab=readme-ov-file#with-helm) (as demonstrated below), with Kustomize, or manually via a set of YAML manifests.

These steps require the NFS server's IP address or DNS host name as well as the NFS exported path from [above](#NFSServer). In the following example the server's DNS name is `nfsserver.example.org` and the exported path on that server is `/exports/malcolm/nfs-subdir-provisioner`. Note that although the NFS server's export path is actually `/exports`, the nfs-subdir-external-provisioner can point to a sub-directory within the exported path (e.g., `/exports/malcolm/nfs-subdir-provisioner`) to keep the files created by Malcolm contained to that directory.

Add the Helm repo, then install the provisioner, minimally with the `nfs.server` and `nfs.path` parameters. Other user-configurable options are also noted here by superscript (ᵃ, ᵇ, etc.). See the key beneath the example.
 
```bash
$ helm repo add nfs-subdir-external-provisioner https://kubernetes-sigs.github.io/nfs-subdir-external-provisioner
$ helm install nfs-subdir-external-provisionerᵃ nfs-subdir-external-provisioner/nfs-subdir-external-provisioner \
    -n defaultᵇ \
    --set nfs.server=nfsserver.example.orgᶜ \
    --set nfs.path=/exports/malcolm/nfs-subdir-provisionerᵈ \
    --set storageClass.name=nfs-clientᵉ \
    --set storageClass.provisionerName=cluster.local/nfs-subdir-external-provisionerᶠ \
    --set fullnameOverride=nfs-subdir-external-provisionerᵍ
```

**Key:**

* a - **Release name** (must be unique within the namespace)
* b - **Namespace** into which the provisioner will be installed
* c - **NFS server** hostname/IP hosting the export (**required**)
* d - **NFS export path** on the server (base directory under which subdirectories/PVs will be created) (**required**)
* e - **StorageClass name** that will be created ([to be specified as](#NFSMalcolmConfig) `storage_class_name` in `values.yaml`)
* f - **Provisioner name/ID** for this instance (must be unique cluster-wide if you run multiple provisioners)
* g - **fullnameOverride** for Kubernetes object naming (useful to avoid name collisions / make resources easier to identify)

Ensure the storage class was successfully deployed:

```bash
$ kubectl get sc -A
NAME                   PROVISIONER                                     RECLAIMPOLICY   VOLUMEBINDINGMODE      ALLOWVOLUMEEXPANSION   AGE
nfs-client             cluster.local/nfs-subdir-external-provisioner   Delete          Immediate              true                   16s
```

A new `nfs-subdir-external-provisioner` should be running in the default namespace:

```bash
$ kubectl get pods -A
NAMESPACE       NAME                                               READYs   STATUS              RESTARTS      AGE
default         nfs-subdir-external-provisioner-7ff748465c-ssf7s   1/1     Running             0             32s
```

### <a name="NFSTest"></a>Test the newly installed nfs-subdir-external-provisioner

Two YAML files are needed to test the provisioner configuration. The [first](https://raw.githubusercontent.com/kubernetes-sigs/nfs-subdir-external-provisioner/master/deploy/test-claim.yaml) defines a PersistentVolumeClaim that leverages the nfs-subdir-external-provisioner.

```yaml
kind: PersistentVolumeClaim
apiVersion: v1
metadata:
  name: test-claim
spec:
  storageClassName: nfs-client
  accessModes:
    - ReadWriteMany
  resources:
    requests:
      storage: 1Mi
```

Note that `storageClassName` is set to `nfs-client` which matches the output of the `kubectl get sc -A` command above.

 
The other [test file](https://raw.githubusercontent.com/kubernetes-sigs/nfs-subdir-external-provisioner/master/deploy/test-pod.yaml) defines a pod to make use of the newly created PersistentVolumeClaim.

```yaml
kind: Pod
apiVersion: v1
metadata:
  name: test-pod
spec:
  containers:
  - name: test-pod
    image: busybox:stable
    command:
      - "/bin/sh"
    args:
      - "-c"
      - "touch /mnt/SUCCESS && exit 0 || exit 1"
    volumeMounts:
      - name: nfs-pvc
        mountPath: "/mnt"
  restartPolicy: "Never"
  volumes:
    - name: nfs-pvc
      persistentVolumeClaim:
        claimName: test-claim
```

This pod definition lists `test-claim` in the `volumes:` section at the bottom of the file which matches the PersistentVolumeClaim's `name` field above and ties the two together.

Both of these test files are avalabile as part of the nfs-subdir-external-provisioner source code and can be deployed directly from GitHub:

```bash
$ kubectl create \
  -f https://raw.githubusercontent.com/kubernetes-sigs/nfs-subdir-external-provisioner/master/deploy/test-claim.yaml \
  -f https://raw.githubusercontent.com/kubernetes-sigs/nfs-subdir-external-provisioner/master/deploy/test-pod.yaml
persistentvolumeclaim/test-claim created
pod/test-pod created
```

Verify the PersistentVolumeClaim was created and has a status of `Bound`:

```bash
$ kubectl get pvc
NAME         STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS   VOLUMEATTRIBUTESCLASS   AGE
test-claim   Bound    pvc-49649079-ffc5-402e-a6da-b3be50978e02   1Mi        RWX            nfs-client     <unset>                 100s
```

Test that the pod is running:

```bash
$ kubectl get pods -n default
NAME                                               READY   STATUS      RESTARTS   AGE
nfs-subdir-external-provisioner-7ff748465c-q5hbl   1/1     Running     0          27d
test-pod                                           0/1     Completed   0          7m31s
```

The PerstentVolumeClaim should make a new directory in the NFS export and the pod is designed to exit after creating a `SUCCESS` file in that directory. `test-pod` shows a status of `Completed` because the pod already started, created the file, and exited. Check the NFS directory to verify a new directory has been created and it contains a file named `SUCCESS`.

```bash
$ ls -al
total 0
drwxrwxrwx  3 1000  1000  81 Jan 15 09:58 .
drwxrwxrwx 10 1000  1000 213 Jan 18 08:02 ..
drwxrwxrwx  2 root  root  21 Jan 15 09:58 default-test-claim-pvc-20de4d0b-3e1c-4e7b-83c9-d6915a483328
```

The directory should contain one file which was created when the pod started:

```bash
$ ls default-test-claim-pvc-20de4d0b-3e1c-4e7b-83c9-d6915a483328
SUCCESS
```

Delete the pod and the PersistentVolumeClaim using the same YAML files used to create them:

```bash
$ kubectl delete \
  -f https://raw.githubusercontent.com/kubernetes-sigs/nfs-subdir-external-provisioner/master/deploy/test-claim.yaml \
  -f https://raw.githubusercontent.com/kubernetes-sigs/nfs-subdir-external-provisioner/master/deploy/test-pod.yaml
persistentvolumeclaim "test-claim" deleted
pod "test-pod" deleted
```

The NFS directory will be renamed as `archived-default-test-claim-pvc...` and can be manually deleted.

```bash
rm -rf archived-default-test-claim-pvc-20de4d0b-3e1c-4e7b-83c9-d6915a483328/
```

### <a name="NFSMalcolmConfig"></a>Configure Malcolm-Helm to use the nfs-subdir-external-provisioner

With the NFS server exports configured correctly and the Kubernetes nfs-subdir-external-provisioner able to access them for PersistentVolumeClaims, Malcolm-Helm is ready to be configured for deployment. As stated [above](#StorageProvisioner), the Malcolm-Helm [`values.yaml` file](https://github.com/idaholab/Malcolm-Helm/blob/main/chart/values.yaml) doesn't specify a storage class which is defined at the top of `values.yaml` as `storage_class_name:`. You can either set your cluster's default StorageClass object (see [above](#StorageProvisioner)) or change the `storage_class_name:` value to `nfs-client` which will explicitly leverage the `nfs-subpath-external-provisioner` and the NFS server exports:

```yaml
# The StorageClass used for Malcolm persistent volumes. 
# Defaults to "" which uses your cluser's default Kubernetes StorageClass.
# (can be overridden on a per-component basis in the storage: section below) 
#
# Check your cluster's default StorageClass with: "kubectl get storageclass"
# You should see a list of installed storage classes and, potentially, one marked "default"
#
#   $ kubectl get storageclass
#   NAME                   PROVISIONER                                     
#   local-path (default)   rancher.io/local-path                           
#   nfs-client             cluster.local/nfs-subdir-external-provisioner   
#
# Change your default StorageClass with "kubectl patch storageclass"
#
#   $ kubectl patch storageclass nfs-client -p '{"metadata": {"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
#   storageclass.storage.k8s.io/nfs-client patched
# 
# (Note: more than one StorageClass can be set to default. Patch with "is-default-class": "false" to disable unwated defaults.)
# see: https://kubernetes.io/docs/tasks/administer-cluster/change-default-storage-class/
#
# The selected StorageClass must support the ReadWriteMany access mode. You can also override it at install time, e.g.:
#   helm install --set "storage_class_name=nfs-client"
storage_class_name: nfs-client
```

If further customization were needed -- for example, using different storage classes for different claims -- it could be accomplished by overriding the individual claims with `classNameOverride` in the `storage:` section of `values.yaml`.

Now, follow the [Installation procedures](#HelmRepoQuickstart) section above to deploy the Malcolm-Helm chart into your cluser.

```bash
$ cd /path/to/Malcolm-Helm
$ helm install malcolm chart/ -n malcolm --create-namespace
NAME: malcolm
LAST DEPLOYED: Tue Jul 15 13:35:51 2025
NAMESPACE: malcolm
STATUS: deployed
REVISION: 1
TEST SUITE: None
```

The Malcolm-Helm pods should all be `Running` after a few minutes:

```bash
$ kubectl get pods -n malcolm
NAME                                           READY   STATUS    RESTARTS AGE
api-deployment-ccd48474-9gnwl                  1/1     Running   0        46s
arkime-deployment-7f5dc4fcd8-t24vn             1/1     Running   0        47s
dashboards-deployment-6f9c4c6d7d-t9lpn         1/1     Running   0        45s
dashboards-helper-deployment-7bc86896c-nxbvp   1/1     Running   0        47s
filebeat-offline-deployment-68b9d6dd5f-ghjm8   1/1     Running   0        46s
filescan-deployment-8cf9c7595-kh8xw            1/1     Running   0        47s
freq-deployment-7d8dd4d88b-jdkkv               1/1     Running   0        47s
htadmin-deployment-55d89f4967-f46l7            1/1     Running   0        47s
logstash-deployment-6479dbd4c9-bmvrq           1/1     Running   0        45s
logstash-deployment-6479dbd4c9-pq5wg           1/1     Running   0        46s
logstash-deployment-6479dbd4c9-px56c           1/1     Running   0        45s
logstash-deployment-6479dbd4c9-vccc7           1/1     Running   0        45s
netbox-deployment-58d7b6bf9f-dtpd6             1/1     Running   0        47s
nginx-proxy-deployment-77c9cfc9cc-7wjt4        1/1     Running   0        47s
opensearch-0                                   1/1     Running   0        47s
pcap-monitor-deployment-5ddffb999f-g5wsx       1/1     Running   0        47s
postgres-statefulset-0                         1/1     Running   0        47s
valkey-cache-deployment-86b95b5c75-hnn9b        1/1     Running   0        47s
valkey-deployment-659ffb44b6-krtv9              1/1     Running   0        47s
strelka-backend-deployment-588b8d6bd9-bgplg    1/1     Running   0        47s
strelka-frontend-deployment-7fddf7989c-sdsr7   1/1     Running   0        45s
strelka-manager-deployment-6bb9d67d97-lpd4q    1/1     Running   0        46s
suricata-offline-deployment-85654c77df-9ps6x   1/1     Running   0        45s
upload-deployment-795dd4998f-qdvl8             1/1     Running   0        45s
zeek-offline-deployment-5c76b6f9bd-v98bt       1/1     Running   0        46s
```

The PersistentVolumeClaims should be bound:

```bash
$ kubectl get pvc -n malcolm
NAME                                    STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS   VOLUMEATTRIBUTESCLASS   AGE
config-claim                            Bound    pvc-90dd6987-12c3-45d5-8acb-516db28e1104   25Gi       RWX            nfs-client     <unset>                 3m12s
opensearch-backup-claim-opensearch-0    Bound    pvc-b5534ea1-e370-4e71-b0fc-434773d34f9d   25Gi       RWO            nfs-client     <unset>                 3m12s
opensearch-claim-opensearch-0           Bound    pvc-cc824212-3ce0-40a2-9e41-3e630e3e9903   25Gi       RWO            nfs-client     <unset>                 3m12s
pcap-claim                              Bound    pvc-412ec10b-ea5d-46e6-8a6a-53aeb7109441   25Gi       RWX            nfs-client     <unset>                 3m12s
postgres-claim-postgres-statefulset-0   Bound    pvc-ba220505-d4d7-43b3-beaf-d15ec0dce900   15Gi       RWO            nfs-client     <unset>                 3m12s
runtime-logs-claim                      Bound    pvc-03dd17f9-18a4-4cc6-a2a0-a8a3d5986a7b   25Gi       RWX            nfs-client     <unset>                 3m12s
suricata-claim-offline                  Bound    pvc-5897418a-5801-4dac-9d4b-074d101fc3bd   25Gi       RWX            nfs-client     <unset>                 3m12s
zeek-claim                              Bound    pvc-c30307ae-41e2-4a02-aff2-8143a17128cb   25Gi       RWX            nfs-client     <unset>                 3m12s
```

And several sub-directories will have been created under the NFS server's exported path:

```bash
$ ls -al
total 4
drwxrwxrwx 11 1000  1000   4096 Jan 15 13:35 .
drwxrwxrwx 10 1000  1000   213 Jan 18 08:02 ..
drwxrwxrwx  8 root  root   116 Jan 15 13:35 malcolm-config-claim-pvc-90dd6987-12c3-45d5-8acb-516db28e1104
drwxrwxrwx  2 root  root   6 Jan 15 13:35 malcolm-opensearch-backup-claim-opensearch-0-pvc-b5534ea1-e370-4e71-b0fc-434773d34f9d
drwxrwxrwx  4 root  root   49 Jan 15 13:36 malcolm-opensearch-claim-opensearch-0-pvc-cc824212-3ce0-40a2-9e41-3e630e3e9903
drwxrwxrwx  4 root  root   49 Jan 15 13:35 malcolm-pcap-claim-pvc-412ec10b-ea5d-46e6-8a6a-53aeb7109441
drwxrwxrwx  3 root  root   22 Jan 15 13:36 malcolm-postgres-claim-postgres-statefulset-0-pvc-ba220505-d4d7-43b3-beaf-d15ec0dce900
drwxrwxrwx  3 root  root   27 Jan 15 13:35 malcolm-runtime-logs-claim-pvc-03dd17f9-18a4-4cc6-a2a0-a8a3d5986a7b
drwxrwxrwx  2 1000  1000   54 Jan 15 13:36 malcolm-suricata-claim-offline-pvc-5897418a-5801-4dac-9d4b-074d101fc3bd
drwxrwxrwx  7 root  root   109 Jan 15 13:35 malcolm-zeek-claim-pvc-c30307ae-41e2-4a02-aff2-8143a17128cb
```

## <a name="HelmChartUpdate"></a>Updating Malcolm-Helm for a New Malcolm Release

Upgrading Malcolm-Helm to a new version of Malcolm requires manually applying the changes between the current and desired versions. To find the current version of Malcolm used by Malcolm-Helm, check the `appVersion` in the `./chart/Chart.yaml` file.

Here’s a step-by-step guide for updating Malcolm-Helm to support a new version of Malcolm. The following example demonstrates updating from version `24.09.0` to `24.11.0`.

1. Visit Malcolm's [releases page](http://github.com/idaholab/Malcolm/releases) on GitHub and read the release notes for the new version of Malcolm, especially the section on **Configuration changes** towards the bottom if it is present.

2. In a working copy of the Malcolm-Helm repository, check out the Malcolm-Helm branch containing the current version of the chart (e.g., `24.07.0`):

```bash
$ git checkout main
git checkout main
Your branch is up to date with 'idaholab/main'.

$ grep -Pi "^(app)?Version" chart/Chart.yaml
version: 25.9.0
appVersion: "25.09.0"
```

3. In a working copy of the [Malcolm repository](https://github.com/idaholab/Malcolm), check out the Malcolm branch matching the current version supported by Malcolm-Helm (e.g., `24.09.0`):

```bash
$ git checkout v25.09.0
Note: switching to 'v25.09.0'.

...

HEAD is now at b77e3eb3 Merge branch 'staging' of https://github.com/idaholab/Malcolm
```

4. View the changes between the current version (`v25.09.0`) and the new desired version (`v25.11.0`) and make note of any changes that may need to be reflected in the Helm chart.
    * This can be done either of two ways:
        - Using `git difftool` (e.g., `git difftool -d v25.09.0..v25.11.0`)
        - Using a web browser using GitHub's `compare` tool with a URL like [https://github.com/idaholab/Malcolm/compare/**v25.09.0**...**v25.11.0**?files#files_bucket](https://github.com/idaholab/Malcolm/compare/v25.09.0...v25.11.0?files#files_bucket)
    * Make particular note of changes to the [environment variable files in `./config`](https://github.com/idaholab/Malcolm/tree/main/config) as they will most likely need to be modified accordingly in the Helm chart.

5. For each relevant change identified in step 4, modify the corresponding files in Malcolm-Helm to reflect the updates. Ensure that all necessary changes are accurately mirrored.

6. Launch an instance of Malcolm-Helm to verify the upgrade, ensuring there are no breaking changes and that the system functions as expected.


## <a name="CloudDeployment"></a>Deploying Malcolm-Helm on Cloud Service Providers

Please see the documentation pages for each cloud service provider below:

  [**Deploying Malcolm-Helm on Azure**](docs/Azure.md)


## <a name="MultiOpenSeachNodes"></a>Using Multiple OpenSearch Nodes

Malcom-Helm allows for [single OpenSearch node deployments](chart/values.yaml#L245) or (with singleNode mode disabled) you can specify [Multiple OpenSearch replicas](chart/values.yaml#L248). The nodes need a shared CA for their TLS certificates, which the chart now generates automatically (see [OpenSearch node CA](#OpenSearchCA)). Please see the [Deploying Multiple OpenSearch Replicas](docs/MultipleOpenSeachReplicas.md) documentation page for using your own CA and other special considerations with multi-node deployments.
