{{/*
Gets elasticsearch password either from a defined secret or grabs the one specified
in values.yaml file directly.
*/}}
{{- define "malcolm.elasticsearchpassword" -}}
    {{- if .Values.external_elasticsearch.password }}
        {{- printf "%s" .Values.external_elasticsearch.password }}
    {{- else if .Values.external_elasticsearch.elastic_secret_name }}
        {{- $elastic_secret := (lookup "v1" "Secret" .Values.external_elasticsearch.namespace .Values.external_elasticsearch.elastic_secret_name).data }}
        {{- $elastic_password := get $elastic_secret "password" | b64dec }}
        {{- printf "%s" $elastic_password }}
    {{- else }}
        {{- printf "%s" "" }}
    {{- end }}
{{- end }}


{{/*
Get whether or not opensearch is local or remote.
*/}}
{{- define "malcolm.opensearchprimary" -}}
    {{- if .Values.opensearch.enabled }}
        {{- printf "%s" "opensearch-local" }}
    {{- else if .Values.external_elasticsearch.enabled }}
        {{- printf "%s" "elasticsearch-remote" }}
    {{- else }}
        {{- printf "%s" "opensearch-local" }}
    {{- end }}
{{- end }}

{{/*
Get Opensearch or Elasticsearch url.
*/}}
{{- define "malcolm.opensearchprimaryurl" -}}
{{- if .Values.opensearch.enabled }}
    {{- printf "%s" .Values.opensearch.url }}
{{- else if .Values.external_elasticsearch.enabled }}
    {{- $url := .Values.external_elasticsearch.url }}
    {{- if .Values.external_elasticsearch.username }}
        {{- $parts := split "://" .Values.external_elasticsearch.url }}
        {{- $url := printf "%s://%s" $parts._0 .Values.external_elasticsearch.username }}
        {{- $elastic_password := include "malcolm.elasticsearchpassword" . -}}
        {{- if $elastic_password }}
            {{- $url = printf "%s:%s" $url $elastic_password }}
        {{- end }}
        {{- $url = printf "%s@%s" $url $parts._1 }}
        {{- printf "%s" $url }}
    {{- else }}
        {{- printf "%s" $url }}
    {{- end }}
{{- else }}
    {{- printf "%s" .Values.opensearch.url }}
{{- end }}
{{- end }}


{{/*
Get Opensearch or Elasticsearch dashboards url. TODO figure out a way to refactor this so
I am not duplicating this template code.
*/}}
{{- define "malcolm.dashboardsurl" -}}
{{- if .Values.opensearch.enabled }}
    {{- printf "%s" .Values.opensearch.dashboards_url }}
{{- else if .Values.external_elasticsearch.enabled }}
    {{- $url := .Values.external_elasticsearch.dashboards_url }}
    {{- if .Values.external_elasticsearch.username }}
        {{- $parts := split "://" .Values.external_elasticsearch.dashboards_url }}
        {{- $url := printf "%s://%s" $parts._0 .Values.external_elasticsearch.username }}
        {{- $elastic_password := include "malcolm.elasticsearchpassword" . -}}
        {{- if $elastic_password }}
            {{- $url = printf "%s:%s" $url $elastic_password }}
        {{- end }}
        {{- $url = printf "%s@%s" $url $parts._1 }}
        {{- printf "%s" $url }}
    {{- else }}
        {{- printf "%s" $url }}
    {{- end }}
{{- else }}
    {{- printf "%s" .Values.opensearch.dashboards_url }}
{{- end }}
{{- end }}


{{/*
Used for secret generation for the opensearch-curlrc Kubernetes secret
*/}}
{{- define "malcolm.curlrc" -}}
{{- if .Values.external_elasticsearch.username }}
    {{- $elastic_password := include "malcolm.elasticsearchpassword" . -}}
    {{- if $elastic_password }}
        {{- printf "--user %s:%s \n--insecure " .Values.external_elasticsearch.username $elastic_password | b64enc | quote }}
    {{- else }}
        {{- printf "--user %s \n--insecure " .Values.external_elasticsearch.username | b64enc | quote }}
    {{- end }}
{{- else }}
    {{- "" | b64enc | quote }}
{{- end }}
{{- end }}


{{- define "malcolm.nodeCount" -}}
{{- $labelKey := .Values.node_count_label.key | default "" }}
{{- $labelValue := .Values.node_count_label.value | default "" }}
{{- $nodeCount := 0 }}

{{- range $index, $obj := (lookup "v1" "Node" "" "").items }}
  {{- if index $obj.metadata.labels $labelKey | default "" | eq $labelValue }}
    {{- $nodeCount = add $nodeCount 1 }}
  {{- end }}
{{- end }}

{{- $nodeCount }}
{{- end }}


{{/*
Name of the Secret holding the CA (ca.crt, ca.key) that signs every OpenSearch node's
transport certificate: opensearch.existingCASecretName if set, otherwise the
"opensearch-ca" Secret that the secret-init Job generates for a multi-node cluster.
Empty for a single node without an existing Secret, which needs no shared CA.
*/}}
{{- define "malcolm.opensearch.caSecretName" -}}
{{- if .Values.opensearch.existingCASecretName -}}
{{- .Values.opensearch.existingCASecretName -}}
{{- else if and .Values.opensearch.enabled (not .Values.opensearch.singleNode) -}}
opensearch-ca
{{- end -}}
{{- end }}

{{/*
Name of the OpenSearch CA Secret the secret-init Job should generate, or empty when
the chart uses an existing one or doesn't need one.
*/}}
{{- define "malcolm.opensearch.generatedCASecretName" -}}
{{- if not .Values.opensearch.existingCASecretName -}}
{{- include "malcolm.opensearch.caSecretName" . -}}
{{- end -}}
{{- end }}

{{/*
Size limit for Zeek-extracted files (FILESCAN_PRUNE_THRESHOLD_MAX_SIZE), as a whole number
of decimal gigabytes, which the image's prune_files.sh reads without needing to parse a
size. "auto" is half of the zeek-claim PVC size, where the files are written. A plain
number is taken as gigabytes, and sizes such as 20G, 500M, 1T, 50Gi or 50GiB are converted.
Results round down to whole gigabytes, with a minimum of 1. 0 disables the size trigger. Fails if the value can't be read as a size.
*/}}
{{- define "malcolm.filescan.pruneMaxSize" -}}
{{- $env := ternary .Values.filescan_env.production .Values.filescan_env.development .Values.is_production -}}
{{- $storage := ternary .Values.storage.production .Values.storage.development .Values.is_production -}}
{{- $raw := toString $env.extracted_file_prune_threshold_max_size | trim -}}
{{- $what := "filescan_env.<env>.extracted_file_prune_threshold_max_size" -}}
{{- $fraction := 1.0 -}}
{{- if or (eq (lower $raw) "auto") (eq $raw "") -}}
{{- $raw = toString $storage.zeek_claim.size | trim -}}
{{- $what = "storage.<env>.zeek_claim.size (used by extracted_file_prune_threshold_max_size: auto)" -}}
{{- $fraction = 0.5 -}}
{{- else if regexMatch `^[0-9]+(\.[0-9]+)?$` $raw -}}
{{- $raw = printf "%sG" $raw -}}
{{- end -}}
{{- $m := regexFindAll `^([0-9]+(?:\.[0-9]+)?)\s*([kKMGTPE]i?B?|B)?$` $raw 1 -}}
{{- if not $m -}}
{{- fail (printf "%s is %q; use a whole number of gigabytes or a size such as 20G, 500M or 1T" $what $raw) -}}
{{- end -}}
{{- $num := float64 (regexReplaceAll "[^0-9.].*$" $raw "") -}}
{{- $unit := regexReplaceAll `^[0-9.]+\s*` $raw "" | trimSuffix "B" | upper -}}
{{- $pow := dict "" 0 "K" 1 "M" 2 "G" 3 "T" 4 "P" 5 "E" 6 -}}
{{- $base := 1000.0 -}}
{{- if hasSuffix "I" $unit }}{{ $base = 1024.0 }}{{ $unit = trimSuffix "I" $unit }}{{ end -}}
{{- $bytes := $num -}}
{{- range until (int (get $pow $unit)) }}{{ $bytes = mulf $bytes $base }}{{ end -}}
{{- $gb := floor (divf (mulf $bytes $fraction) 1000000000.0) | int -}}
{{- if and (eq $gb 0) (gt $bytes 0.0) }}{{ $gb = 1 }}{{ end -}}
{{- $gb -}}
{{- end }}

{{/*
PCAP rotation size in megabytes (PCAP_ROTATE_MEGABYTES, read by live Arkime as
maxFileSizeG = MB / 1024 and by tcpdump/netsniff-ng). Taken from
pcap_capture_env.pcap_rotate_gigabytes, or from the older pcap_rotate_megabytes if set.
Fails below 1 GB: the megabytes unit made values like "4" (4 MB, not 4 GB) easy to set
by mistake, and the nodes then fill with tiny PCAP files.
*/}}
{{- define "malcolm.pcapRotateMegabytes" -}}
{{- $pc := .Values.pcap_capture_env -}}
{{- $minMB := 1024 -}}
{{- $legacy := $pc.pcap_rotate_megabytes -}}
{{- if and (not (kindIs "invalid" $legacy)) (ne (toString $legacy) "") -}}
{{- $mb := int $legacy -}}
{{- if lt $mb $minMB -}}
{{- fail (printf "pcap_capture_env.pcap_rotate_megabytes is %v, which is in MEGABYTES (%v MB). The minimum is %d (1 GB). Set pcap_capture_env.pcap_rotate_gigabytes instead (e.g. 20 for 20 GB) and remove pcap_rotate_megabytes." $legacy $legacy $minMB) -}}
{{- end -}}
{{- $mb -}}
{{- else -}}
{{- $gb := $pc.pcap_rotate_gigabytes -}}
{{- if kindIs "invalid" $gb }}{{ $gb = 20 }}{{ end -}}
{{- $gbf := float64 $gb -}}
{{- if lt $gbf 1.0 -}}
{{- fail (printf "pcap_capture_env.pcap_rotate_gigabytes is %v; it must be a number of gigabytes, at least 1." $gb) -}}
{{- end -}}
{{- int (mulf $gbf 1024) -}}
{{- end -}}
{{- end }}

{{/*
Used to generate discovery seed hosts for opensearch
*/}}
{{- define "malcolm.discoverySeeds" }}
{{- $replicas := int (.Values.opensearch.replicas) }}
{{- range $index, $value := until $replicas -}}
opensearch-{{ $index }}.opensearch-headless.{{ $.Release.Namespace }}.svc.cluster.local:9300,
{{- end -}}
{{- end }}

{{/*
Used to generate manager nodes for opensearch
*/}}
{{- define "malcolm.managerNodes" }}
{{- $replicas := int (.Values.opensearch.replicas) }}
{{- range $index, $value := until $replicas -}}
opensearch-{{ $index }},
{{- end -}}
{{- end }}

{{/*
Generate extra secrets for database
*/}}
{{- define "netbox.databaseExtravars" }}
{{- range $index, $value := .Values.postgres.extra_secrets }}
apiVersion: v1
kind: Secret
type: Opaque
  {{- range $key, $value1 := $value }}
metadata:
  name: {{ $key }}
data:
    {{- range $key1, $value2 := $value1 }}
        {{- if $value2 }}
  {{ $key1 }}: {{ $value2 | b64enc }}
        {{- else }}
  {{ $key1 }}: {{ $.Values.postgres.password | b64enc }}
        {{- end }}
    {{- end }}
  {{- end }}
---
{{- end }}
{{- end }}

{{- define "malcolm.beatstemplate" }}
{
  "index_patterns" : ["{{ .index_patterns }}"],
  "composed_of": [
    "ecs_base",
    "ecs_ecs",
    "ecs_event",
    "ecs_agent",
    "ecs_client",
    "ecs_destination",
    "ecs_error",
    "ecs_file",
    "ecs_host",
    "ecs_http",
    "ecs_log",
    "ecs_network",
    "ecs_process",
    "ecs_related",
    "ecs_server",
    "ecs_service",
    "ecs_source",
    "ecs_threat",
    "ecs_url",
    "ecs_user",
    "ecs_user_agent",
    "custom_miscbeat",
    "custom_suricata_stats",
    "custom_winlog",
    "custom_zeek_diagnostic"
  ],
  "template" :{
    "settings" : {
      "index" : {
        "lifecycle.name": "{{ .ilm_policy }}",
        "lifecycle.rollover_alias": "{{ .rollover_alias }}",
        "mapping.total_fields.limit" : "6000",
        "mapping.nested_fields.limit" : "250",
        "max_docvalue_fields_search" : "200",
        "default_pipeline": "{{ .default_pipeline }}"
      }
    },
    "mappings": {
      "properties": {
        "timestamp": { "type": "date" },
        "node": { "type": "keyword" },
        "event.result": { "type": "keyword" },
        "os.family": { "type": "keyword" },
        "os.type": { "type": "keyword" }
      }
    }
  }
}
{{- end }}

{{/*
Keep composed_of and mapping.total_fields.limit aligned with
cisagov/Malcolm dashboards/templates/malcolm_template.json for this
appVersion. 26.12.0 Zeek OT fields exceed 6000, so Elasticsearch
rejects the composed malcolm_template and Logstash never binds 9600.
*/}}
{{- define "malcolm.ecstemplate" }}
{
    "index_patterns" : ["{{ .index_patterns }}"],
    "composed_of": [
        "ecs_base",
        "ecs_ecs",
        "ecs_event",
        "ecs_agent",
        "ecs_client",
        "ecs_destination",
        "ecs_error",
        "ecs_file",
        "ecs_host",
        "ecs_http",
        "ecs_log",
        "ecs_network",
        "ecs_process",
        "ecs_related",
        "ecs_rule",
        "ecs_server",
        "ecs_service",
        "ecs_source",
        "ecs_threat",
        "ecs_url",
        "ecs_vulnerability",
        "ecs_user_agent",
        "custom_arkime",
        "custom_otkb",
        "custom_suricata",
        "custom_zeek",
        "custom_zeek_ot",
        "custom_filescan",
        "custom_malcolm_common"
    ],
    "template" :{
        "aliases": {
            "{{ .search_alias }}": {}
        },
        "settings" : {
            "index": {
                "lifecycle.name": "{{ .ilm_policy }}",
                "lifecycle.rollover_alias": "{{ .rollover_alias }}",
                "mapping.total_fields.limit": "7500",
                "mapping.nested_fields.limit": "250",
                "max_docvalue_fields_search": "200",
                "number_of_shards": "{{ .number_of_shards }}",
                "number_of_replicas": "{{ .number_of_replicas }}"
            }
        }
  }
}
{{- end }}