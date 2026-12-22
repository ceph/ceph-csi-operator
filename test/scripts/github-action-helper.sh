#!/usr/bin/env bash

set -xeEo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
# shellcheck disable=SC1091
[ ! -e "${SCRIPT_DIR}"/utils.sh ] || source "${SCRIPT_DIR}"/utils.sh

#############
# VARIABLES #
#############
: "${FUNCTION:=${1}}"

# Rook release used to deploy the Ceph cluster and the NVMe-oF gateway.
# NVMe-oF requires Ceph v20 (Tentacle), which is the default image shipped
# with this Rook release's cluster-test.yaml.
ROOK_VERSION="v1.20.5"

# Namespace where Rook and the Ceph cluster (including the NVMe-oF gateway)
# are deployed.
ROOK_NAMESPACE="rook-ceph"

# Ceph pool holding the RBD images that back NVMe-oF volumes.
NVMEOF_POOL="nvmeof"

function create_extra_disk() {
  sudo apt install -y targetcli-fb open-iscsi
  truncate -s 75G ~/iscsi-disk.img
  sudo targetcli /backstores/fileio create disk1 ~/iscsi-disk.img 75G
  local target_iqn=iqn.2026-02.target.local:disk1
  sudo targetcli /iscsi create ${target_iqn}
  sudo targetcli /iscsi/${target_iqn}/tpg1/luns create /backstores/fileio/disk1
  local init_iqn=iqn.2026-02.initiator.local
  echo "InitiatorName=${init_iqn}" | sudo tee /etc/iscsi/initiatorname.iscsi >/dev/null
  sudo targetcli /iscsi/${target_iqn}/tpg1/acls create ${init_iqn}
  sudo targetcli /iscsi/${target_iqn}/tpg1/acls/${init_iqn} create tpg_lun_or_backstore=lun0 mapped_lun=0
  sudo iscsiadm -m discovery -t sendtargets -p 127.0.0.1
  sudo iscsiadm -m node --login
}

# source https://github.com/rook/rook
function find_extra_block_dev() {
  sudo lsblk >&2
  local extra_dev
  extra_dev="$(find_unused_disk)"
  if [ -z "$extra_dev" ]; then
    create_extra_disk >/dev/stderr
    extra_dev="$(find_unused_disk)"
  fi
  echo "  == find_extra_block_dev(): extra_dev='$extra_dev'" >/dev/stderr # debug in case of future errors
  echo "$extra_dev"                                                       # output of function
}

# find_unused_disk prints the first disk that can hold an OSD, or nothing when
# no usable disk is present.
#
# Only disks without a mounted partition or device-mapper layer are considered:
# the runner can expose the root filesystem on an extra disk (for example a
# dm-linear mapping on top of one), which must never be wiped. Memory-backed
# devices are skipped because ceph-volume rejects devices smaller than 5 GiB,
# which a zram swap device usually is.
find_unused_disk() {
  local min_size=$((5 * 1024 * 1024 * 1024))
  local kname size
  while read -r kname; do
    case "${kname}" in
      loop*|ram*|zram*) continue ;;
    esac
    size="$(sudo lsblk --noheading --nodeps --bytes --output SIZE "/dev/${kname}")"
    if [ -z "${size}" ] || [ "${size}" -lt "${min_size}" ]; then
      continue
    fi
    # a non-empty mountpoint anywhere below the disk means it is in use
    if sudo lsblk --noheading --list --output MOUNTPOINTS "/dev/${kname}" | grep -q .; then
      continue
    fi
    echo "${kname}"

    return 0
  done < <(sudo lsblk --noheading --list --nodeps --output KNAME,TYPE |
    awk '$2=="disk" {print $1}')
}

: "${BLOCK:=$(find_extra_block_dev)}"

# source https://github.com/rook/rook
use_local_disk() {
  BLOCK_DATA_PART="/dev/${BLOCK}1"
  sudo apt purge snapd -y
  sudo dmsetup version || true
  sudo swapoff --all --verbose
  # Create an extra disk if doesn't exist.
  : "$(block_dev)"
  sudo lsblk

  unset pipefail
  mountpoint -q /mnt || return 0
  set pipefail
  sudo umount /mnt
  # search for the device since it keeps changing between sda and sdb
  sudo wipefs --all --force "$BLOCK_DATA_PART"
}

deploy_rook() {
  rook_version="${ROOK_VERSION}"
  # operator-openshift.yaml adds the SCC permissions Rook's own pods need to
  # be admitted on MicroShift; plain operator.yaml is used everywhere else.
  local operator_manifest="${1:-operator.yaml}"
  kubectl_retry create -f https://raw.githubusercontent.com/rook/rook/$rook_version/deploy/examples/common.yaml
  kubectl_retry create -f https://raw.githubusercontent.com/rook/rook/$rook_version/deploy/examples/crds.yaml
  curl https://raw.githubusercontent.com/rook/rook/$rook_version/deploy/examples/"${operator_manifest}" -o operator.yaml
  # Rook v1.20+ dropped its in-tree CSI driver and instead ships ceph-csi-operator
  # CRs (an ImageSet ConfigMap, an OperatorConfig, and per-driver Driver CRs) in
  # operator.yaml. This test deploys its own ceph-csi-operator and CSI CRs, so
  # strip Rook's copies to avoid duplicate/conflicting drivers. Rook then only
  # provides the Ceph cluster (and, for NVMe-oF, the gateway).
  yq eval --inplace 'select(.kind != "Driver" and .kind != "OperatorConfig" and .metadata.name != "rook-csi-operator-image-set-configmap")' operator.yaml
  kubectl_retry create -f operator.yaml
  wait_for_operator_pod_to_be_ready_state
  curl https://raw.githubusercontent.com/rook/rook/$rook_version/deploy/examples/cluster-test.yaml -o cluster-test.yaml
  sed -i "s|#deviceFilter:|deviceFilter: ${BLOCK/\/dev\//}|g" cluster-test.yaml
  # pin the Ceph image to a specific patch release for reproducible CI runs
  sed -i "s|image: quay.io/ceph/ceph:v19|image: quay.io/ceph/ceph:v19.2.5|g" cluster-test.yaml
  cat cluster-test.yaml
  kubectl_retry create -f cluster-test.yaml
  kubectl_retry create -f https://raw.githubusercontent.com/rook/rook/$rook_version/deploy/examples/pool-test.yaml
  kubectl_retry create -f https://raw.githubusercontent.com/rook/rook/$rook_version/deploy/examples/filesystem-test.yaml
  kubectl_retry create -f https://raw.githubusercontent.com/rook/rook/$rook_version/deploy/examples/nfs-test.yaml
  wait_for_mon
  wait_for_osd_pod_to_be_ready_state
  kubectl_retry create -f https://raw.githubusercontent.com/rook/rook/$rook_version/deploy/examples/toolbox.yaml
}

# deploy_nvmeof deploys the Rook-managed NVMe-oF gateway (CephNVMeOFGateway CRD)
# together with everything the ceph-csi NVMe-oF driver needs to provision volumes:
#   * the gateway and its state pool (.nvmeof) via Rook's nvmeof-test.yaml
#   * the "nvmeofpool" CephBlockPool that holds the RBD images backing volumes
# NVMe-oF volumes are RBD-backed, so the StorageClass reuses the RBD CSI secrets
# (rook-csi-rbd-provisioner / rook-csi-rbd-node) that Rook already creates.
# The gateway address is discovered and injected into the StorageClass later, at
# driver-deploy time, by test/scripts/k8s-storage/patch-nvmeof-storageclass.sh.
deploy_nvmeof() {
  # Gateway + its required ".nvmeof" state pool. Requires Ceph v20 (Tentacle).
  kubectl_retry create -f "https://raw.githubusercontent.com/rook/rook/${ROOK_VERSION}/deploy/examples/nvmeof-test.yaml"

  # Data pool that holds the RBD images backing NVMe-oF volumes. Write it to a
  # file so kubectl_retry can safely re-run without a consumed stdin pipe.
  cat <<-EOF > nvmeofpool.yaml
	apiVersion: ceph.rook.io/v1
	kind: CephBlockPool
	metadata:
	  name: ${NVMEOF_POOL}
	  namespace: ${ROOK_NAMESPACE}
	spec:
	  failureDomain: osd
	  replicated:
	    size: 1
	    requireSafeReplicaSize: false
	EOF
  kubectl_retry create -f nvmeofpool.yaml

  wait_for_nvmeof_gateway
}

wait_for_nvmeof_gateway() {
  timeout 300 bash <<-'EOF'
    until [ $(kubectl -n rook-ceph get pod -l app=rook-ceph-nvmeof -o jsonpath='{.items[*].metadata.name}' -o custom-columns=READY:status.containerStatuses[*].ready | grep -c true) -ge 1 ]; do
      echo "waiting for the nvmeof gateway pod to be in ready state"
      sleep 5
    done
EOF
  timeout_command_exit_code
}

wait_for_osd_pod_to_be_ready_state() {
  timeout 200 bash <<-'EOF'
    until [ $(kubectl get pod -l app=rook-ceph-osd -n rook-ceph -o jsonpath='{.items[*].metadata.name}' -o custom-columns=READY:status.containerStatuses[*].ready | grep -c true) -eq 1 ]; do
      echo "waiting for the osd pods to be in ready state"
      sleep 1
    done
EOF
  timeout_command_exit_code
}

wait_for_operator_pod_to_be_ready_state() {
  timeout 100 bash <<-'EOF'
    until [ $(kubectl get pod -l app=rook-ceph-operator -n rook-ceph -o jsonpath='{.items[*].metadata.name}' -o custom-columns=READY:status.containerStatuses[*].ready | grep -c true) -eq 1 ]; do
      echo "waiting for the operator to be in ready state"
      sleep 1
    done
EOF
  timeout_command_exit_code
}

wait_for_mon() {
  timeout 150 bash <<-'EOF'
    until [ $(kubectl -n rook-ceph get deploy -l app=rook-ceph-mon,mon_canary!=true | grep rook-ceph-mon | wc -l | awk '{print $1}' ) -eq 1 ]; do
      echo "$(date) waiting for one mon deployment to exist"
      sleep 2
    done
EOF
  timeout_command_exit_code
}

timeout_command_exit_code() {
  # Capture the exit status of the preceding (timed) command before anything
  # else runs. timeout returns 124 when the command times out.
  local ret=$?
  if [ "${ret}" -ne 124 ]; then
    return 0
  fi

  # On timeout, dump the Ceph cluster state so the failure cause is visible in
  # the CI logs. Every command is best-effort; missing resources must not mask
  # the original timeout.
  echo "Timeout reached; dumping rook-ceph state for debugging" >&2
  kubectl -n rook-ceph logs -l app=rook-ceph-operator --tail=200 || true
  kubectl -n rook-ceph get pods -o wide || true
  kubectl -n rook-ceph get deploy,daemonset -o wide || true
  kubectl -n rook-ceph get cephcluster,cephblockpool,cephfilesystem -o wide || true
  kubectl -n rook-ceph get cephcluster,cephblockpool,cephfilesystem -o yaml || true
  kubectl -n rook-ceph get cephnvmeofgateway -o wide || true
  kubectl -n rook-ceph get events --sort-by=.lastTimestamp || true
  kubectl -n rook-ceph describe pods || true
  exit 1
}

# Load the kernel modules the CSI drivers need. The nodeplugin pods modprobe
# inside the shared host kernel, both on minikube and inside the MicroShift
# container. nvme_tcp must be loadable for the NVMe-oF driver, and NFSv4
# directory delegations are disabled because Ganesha < 9.9 answers
# GET_DIR_DELEGATION with NFS4ERR_OP_ILLEGAL, so every stat() on the mount
# fails with EREMOTEIO on kernel >= 6.19 (nfs-ganesha#1385). Remove once Ceph
# ships Ganesha >= 9.9. Installing the extra kernel modules is best-effort:
# package availability varies across runner kernels; the hard requirements
# are verified at the end.
function load_kernel_modules() {
  sudo apt-get update -y || true
  sudo apt-get install -y "linux-modules-extra-$(uname -r)" \
    || sudo apt-get install -y linux-modules-extra-azure \
    || true
  sudo modprobe nvme_fabrics || true
  sudo modprobe nvme_tcp || true
  if [[ ! -d /sys/module/nvme_tcp ]]; then
    echo "nvme_tcp kernel module is unavailable on this runner kernel: $(uname -r)"
    exit 1
  fi
  sudo modprobe nbd || true
  sudo modprobe nfsv4 2>/dev/null || sudo modprobe nfs 2>/dev/null || true
  local param=/sys/module/nfsv4/parameters/directory_delegations
  if [[ -e "${param}" ]]; then
    echo N | sudo tee ${param}
    [[ "$(sudo cat ${param})" =~ ^(N|0)$ ]]
  else
    echo "nfsv4 module parameter ${param} missing on kernel $(uname -r)"
    exit 1
  fi
}

install_minikube_with_none_driver() {
  CRICTL_VERSION="v1.35.0"
  MINIKUBE_VERSION="v1.38.0"
  kubernetes_version="v1.35.0"

  sudo apt update
  sudo apt install -y conntrack socat
  curl -LO https://storage.googleapis.com/minikube/releases/$MINIKUBE_VERSION/minikube_latest_amd64.deb
  sudo dpkg -i minikube_latest_amd64.deb
  rm -f minikube_latest_amd64.deb

  curl -LO https://github.com/Mirantis/cri-dockerd/releases/download/v0.3.24/cri-dockerd_0.3.24.3-0.ubuntu-focal_amd64.deb
  sudo dpkg -i cri-dockerd_0.3.24.3-0.ubuntu-focal_amd64.deb
  rm -f cri-dockerd_0.3.24.3-0.ubuntu-focal_amd64.deb

  wget https://github.com/kubernetes-sigs/cri-tools/releases/download/$CRICTL_VERSION/crictl-$CRICTL_VERSION-linux-amd64.tar.gz
  sudo tar zxvf crictl-$CRICTL_VERSION-linux-amd64.tar.gz -C /usr/local/bin
  rm -f crictl-$CRICTL_VERSION-linux-amd64.tar.gz
  sudo sysctl fs.protected_regular=0

  CNI_PLUGIN_VERSION="v1.5.1"
  CNI_PLUGIN_TAR="cni-plugins-linux-amd64-$CNI_PLUGIN_VERSION.tgz" # change arch if not on amd64
  CNI_PLUGIN_INSTALL_DIR="/opt/cni/bin"

  curl -LO "https://github.com/containernetworking/plugins/releases/download/$CNI_PLUGIN_VERSION/$CNI_PLUGIN_TAR"
  sudo mkdir -p "$CNI_PLUGIN_INSTALL_DIR"
  sudo tar -xf "$CNI_PLUGIN_TAR" -C "$CNI_PLUGIN_INSTALL_DIR"
  rm "$CNI_PLUGIN_TAR"

  export MINIKUBE_HOME=$HOME CHANGE_MINIKUBE_NONE_USER=true KUBECONFIG=$HOME/.kube/config
  # Pin the runtime to docker (via the cri-dockerd installed above) instead of
  # relying on minikube's auto-detection. This keeps the kubelet reading from the
  # same Docker daemon that `make docker-build` writes to, so the locally built
  # ":test" image is found without a separate image-load step.
  minikube start --kubernetes-version="$kubernetes_version" --driver=none --container-runtime=docker --memory 6g --cpus=2 --addons ingress --cni=calico
  minikube logs
}

# Start a single-node MicroShift cluster (MINC) and point kubectl at it.
function start_microshift() {
  local image="quay.io/minc-org/minc:4.19.0-okd-scos.17-amd64"
  docker pull "$image"
  docker create \
    --hostname 127.0.0.1.nip.io \
    -it --privileged \
    -p 127.0.0.1:6443:6443 \
    --volume /dev:/dev \
    --volume "/lib/modules:/lib/modules:ro" \
    --volume minc-container-storage:/host-container \
    --name microshift \
    "$image"
  docker start microshift
  timeout 360 bash -c 'until docker exec microshift systemctl is-active microshift 2>/dev/null; do sleep 5; done'
  mkdir -p "$HOME/.kube"
  # shellcheck disable=SC2016 # $HOME must expand inside the subshell
  timeout 120 bash -c '
    until docker exec microshift \
      cat /var/lib/microshift/resources/kubeadmin/127.0.0.1.nip.io/kubeconfig \
      >"$HOME/.kube/config" 2>/dev/null && [ -s "$HOME/.kube/config" ]; do
      sleep 5
    done'
  chmod 600 "$HOME/.kube/config"
  kubectl wait --for=condition=Ready node --all --timeout=300s
  kubectl get nodes -o wide
}

# Load the locally built operator image into the container storage inside the
# MicroShift container.
function load_image_into_microshift() {
  local image="quay.io/cephcsi/ceph-csi-operator:test"
  docker save "${image}" | docker exec -i microshift podman load
  docker exec microshift podman image exists "${image}"
  docker exec microshift crictl images | grep -F 'ceph-csi-operator'
}

########
# MAIN #
########

FUNCTION="$1"
shift # remove function arg now that we've recorded it
# call the function with the remainder of the user-provided args
if ! $FUNCTION "$@"; then
  echo "Call to $FUNCTION was not successful" >&2
  exit 1
fi
