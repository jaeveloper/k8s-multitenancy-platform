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
  # Azure ILB hairpin fix: CP nodes in the backend pool cannot reach the ILB VIP (hairpin).
  # This service waits for kubeadm to write its conf files, then patches every
  # /etc/kubernetes/*.conf to use the node's own IP instead of the ILB VIP.
  # lb_vip is injected by Terraform templatefile — no hardcoded IPs in this script.
  - |
    cat > /usr/local/bin/fix-kubelet-ilb.sh << 'SCRIPT'
    #!/bin/bash
    # Wait for kubeadm to write kubelet.conf (last conf written by kubeadm init/join)
    while [ ! -f /etc/kubernetes/kubelet.conf ]; do sleep 5; done
    sleep 10
    # Use this node's own primary IP — present in the API server cert SANs
    NODE_IP=$(hostname -I | awk '{print $1}')
    # Patch every kubeconfig under /etc/kubernetes (admin.conf, super-admin.conf, kubelet.conf, etc.)
    grep -rl "${lb_vip}" /etc/kubernetes/ | xargs sed -i "s|server: https://${lb_vip}:6443|server: https://$${NODE_IP}:6443|g"
    # Patch user kubeconfig if already present
    for cfg in /root/.kube/config /home/azureuser/.kube/config; do
      [ -f "$cfg" ] && sed -i "s|server: https://${lb_vip}:6443|server: https://$${NODE_IP}:6443|g" "$cfg"
    done
    systemctl restart kubelet
    systemctl disable fix-kubelet-ilb.service
    SCRIPT
  - chmod +x /usr/local/bin/fix-kubelet-ilb.sh
  - |
    cat > /etc/systemd/system/fix-kubelet-ilb.service << 'UNIT'
    [Unit]
    Description=Fix kubelet.conf Azure ILB hairpin
    After=network.target
    [Service]
    Type=oneshot
    ExecStart=/usr/local/bin/fix-kubelet-ilb.sh
    RemainAfterExit=yes
    [Install]
    WantedBy=multi-user.target
    UNIT
  - systemctl enable fix-kubelet-ilb.service
  # Add Kubernetes apt repository (v1.32)
  - mkdir -p /etc/apt/keyrings
  - curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.32/deb/Release.key | gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
  - echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.32/deb/ /' | tee /etc/apt/sources.list.d/kubernetes.list
  - apt-get update -y
  - apt-get install -y kubelet kubeadm kubectl
  # Pin versions so apt upgrade does not break the cluster
  - apt-mark hold kubelet kubeadm kubectl
  - systemctl enable kubelet
