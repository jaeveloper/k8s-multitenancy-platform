#cloud-config
package_update: true
package_upgrade: false

write_files:
  # Load required kernel modules on every boot
  - path: /etc/modules-load.d/k8s.conf
    content: |
      overlay
      br_netfilter
  # Required sysctl params for Kubernetes networking
  - path: /etc/sysctl.d/k8s.conf
    content: |
      net.bridge.bridge-nf-call-iptables  = 1
      net.bridge.bridge-nf-call-ip6tables = 1
      net.ipv4.ip_forward                 = 1

packages:
  - containerd
  - apt-transport-https
  - ca-certificates
  - curl
  - gpg

runcmd:
  # Load kernel modules immediately (also persistent via modules-load.d)
  - modprobe overlay
  - modprobe br_netfilter
  # Apply sysctl params
  - sysctl --system
  # Disable swap — kubelet will not start if swap is active
  - swapoff -a
  - sed -i '/ swap / s/^\(.*\)$/#\1/g' /etc/fstab
  # Configure containerd with systemd cgroup driver (required for kubeadm)
  - mkdir -p /etc/containerd
  - containerd config default | tee /etc/containerd/config.toml
  - sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
  - sed -i 's|sandbox_image = "registry.k8s.io/pause:3.8"|sandbox_image = "registry.k8s.io/pause:3.10"|' /etc/containerd/config.toml
  - systemctl restart containerd
  - systemctl enable containerd
  # Add Kubernetes apt repository (v1.32)
  - mkdir -p /etc/apt/keyrings
  - curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.32/deb/Release.key | gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
  - echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.32/deb/ /' | tee /etc/apt/sources.list.d/kubernetes.list
  - apt-get update -y
  - apt-get install -y kubelet kubeadm kubectl
  # Pin versions so apt upgrade does not break the cluster
  - apt-mark hold kubelet kubeadm kubectl
  - systemctl enable kubelet
  # Register this node with a tenant label so the scheduler can apply
  # nodeAffinity rules — must be in place before kubeadm join runs.
  # The Kyverno inject-tenant-scheduling policy uses this label to pin
  # tenant pods to their dedicated VMSS pool via requiredDuringScheduling
  # nodeAffinity + matching toleration auto-injection.
  - echo 'KUBELET_EXTRA_ARGS=--node-labels=tenant=${tenant}' > /etc/default/kubelet
  # Tag node with tenant for workload isolation
  - echo "tenant=${tenant}" >> /etc/environment