ARG SHELL_OPERATOR_IMAGE=watering-ai-registry.cn-shanghai.cr.aliyuncs.com/kube-ai-hub/shell-operator:v1.16.4-log-3
FROM ${SHELL_OPERATOR_IMAGE}

ENV ANSIBLE_ROLES_PATH=/kubesphere/installer/roles
ENV LOG_TYPE=color
WORKDIR /kubesphere
ADD controller/* /hooks/kubesphere/

ADD roles /kubesphere/installer/roles
ADD env /kubesphere/results/env
ADD playbooks /kubesphere/playbooks

# The reference ClusterConfiguration. installRunner.py seeds the CR from it when
# a cluster has none (sites that were assembled by hand never created one), so
# the installer has a spec to act on instead of idling.
ADD deploy/cluster-configuration.yaml /kubesphere/installer/deploy/cluster-configuration.yaml

USER kubesphere
