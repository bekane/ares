# TP5 — Guide pratique VM, Open vSwitch et VXLAN

Ce guide accompagne le [sujet du TP5](../../TP5_virtualisation_overlay.pdf).
Le travail se déroule en **deux séances**. Vous installez et configurez
les hôtes, créez les VM et leur raccordement OVS en première séance. Vous
construisez le tunnel VXLAN, puis diagnostiquez un incident en seconde séance.

## Architecture et ressources à préparer

Le binôme utilise **une seule machine physique**. Elle héberge deux VM Ubuntu
Server sans bureau, A et B. Chacune héberge à son tour une VM Alpine via
KVM/Libvirt : `tp5-client` sur A et `tp5-service` sur B. Il s'agit de
**virtualisation imbriquée**, avec OVS et les VTEP dans les VM Ubuntu.

```text
Machine physique — hyperviseur KVM/Libvirt
├── VM Ubuntu A — KVM/Libvirt + OVS
│   └── VM Alpine tp5-client
└── VM Ubuntu B — KVM/Libvirt + OVS
    └── VM Alpine tp5-service
```

Aucune image de VM préconfigurée n'est fournie. Télécharger les ISO officielles,
installer les deux VM Ubuntu Server, puis installer Alpine dans chaque invité.
Les deux disques Alpine sont créés et installés séparément par les étudiants.

| Machine | Profil de départ pour ce laboratoire |
| --- | --- |
| VM Ubuntu A ou B | 2 vCPU, 2 Gio de RAM, disque de 12 Gio au moins |
| VM Alpine sur cet hôte | 1 vCPU, 256 Mio de RAM après installation, disque QCOW2 de 2 Gio |

Pendant l'installation Alpine, allouer 512 Mio à l'invité, puis revenir à
256 Mio après l'arrêt de la VM. Cette mémoire est prélevée dans les 2 Gio de
son hôte Ubuntu. Le PC physique doit disposer des 4 Gio alloués aux deux hôtes,
plus la mémoire nécessaire à son propre système et à l'hyperviseur.

Les étapes ci-dessous préparent aussi les réseaux et les accès : aucun bridge
OVS ni tunnel n'est préconfiguré. Chaque section précise si les commandes
s'exécutent sur le poste physique, dans Ubuntu ou dans Alpine.

| Séance | Étape |
| --- | --- |
| 1 | Créer les réseaux virtuels du poste physique et installer les deux Ubuntu |
| 1 | Installer et vérifier KVM/Libvirt/OVS |
| 1 | Configurer le transport et créer les bridges OVS |
| 1 | Créer les VM et raccorder leurs interfaces |
| 1 | Configurer les invités et le service |
| 1 | Enregistrer le socle sans tunnel |
| 2 | Reprendre et contrôler le socle |
| 2 | Construire le tunnel et valider la référence |
| 2 | Diagnostiquer l'incident |
| 2 | Corriger et vérifier la non-régression |
| 2 | Défendre les choix et les preuves |

Le tableau suivant décrit **la cible à construire**, pas une configuration déjà
présente :

| Élément | Hôte A | Hôte B |
| --- | --- | --- |
| Underlay dédié au binôme | `192.0.2.1/24` | `192.0.2.2/24` |
| MTU underlay | 1500 | 1500 |
| Domaine Libvirt actif | `tp5-client` | `tp5-service` |
| Bridge OVS de données | `br-tp5` | `br-tp5` |
| MAC de la NIC invitée de données | `52:54:00:05:00:01` | `52:54:00:05:00:02` |
| IP invitée de données | `10.110.0.1/24` | `10.110.0.2/24` |
| MTU invitée de données | 1450 | 1450 |
| Port tunnel créé en séance | `vxlan-tp5` | `vxlan-tp5` |

Chaque binôme possède son propre réseau underlay isolé : ces adresses et MAC
ne doivent pas être dupliquées sur un transport partagé. Les interfaces de
management restent séparées du chemin expérimental. Vous adressez l'underlay et
vérifiez sa joignabilité dans les deux sens. Les filtres locaux et intermédiaires
doivent autoriser ICMP et UDP/4789 entre les deux VTEP. Ne pas désactiver
globalement le pare-feu.

**Utiliser des hôtes et VM dédiés à ce laboratoire.** Vérifier que les noms
`tp5-client`, `tp5-service` et `br-tp5` ne désignent pas des ressources existantes
à conserver. Ne pas exécuter ce guide sur un projet actif ou une machine de production.

## Séance 1 — Préparer la machine physique

Toutes les commandes de cette section s'exécutent sur le **poste physique**.
Le parcours de référence utilise KVM/Libvirt, Ubuntu Server 24.04 LTS pour les
hôtes et Alpine Virtual x86_64 pour les invités. Les versions testées sont
Ubuntu 24.04.5 et Alpine 3.24.4. Il faut un accès administrateur au poste.

Vérifier les outils et l'accélération :

```bash
virsh -c qemu:///system list --all
virsh -c qemu:///system net-list --all
command -v virt-install
command -v virt-viewer
sudo virt-host-validate qemu
```

Si les outils de création et de console manquent, installer `virtinst` et
`virt-viewer` sur Debian/Ubuntu, ou `virt-install` et `virt-viewer` sur Fedora,
avec le gestionnaire de paquets du poste. Le compte utilisé par `virt-viewer`
doit pouvoir accéder à `qemu:///system` ; vérifier ce point avec la première
commande, sans `sudo`. Si l'accès est géré par le groupe `libvirt`, y ajouter
le compte avec `sudo usermod -aG libvirt "$USER"`, puis fermer et rouvrir sa
session. Ne pas modifier les permissions du socket Libvirt.

Vérifier la virtualisation imbriquée selon le processeur :

```bash
if [ -r /sys/module/kvm_intel/parameters/nested ]; then
  cat /sys/module/kvm_intel/parameters/nested
elif [ -r /sys/module/kvm_amd/parameters/nested ]; then
  cat /sys/module/kvm_amd/parameters/nested
else
  echo "Module KVM Intel/AMD absent : vérifier les extensions CPU et leur activation."
fi
```

La valeur attendue est `Y` ou `1`. Si elle vaut `N` ou `0`, enregistrer l'option
correspondante, puis redémarrer le poste après avoir arrêté proprement ses VM :

```bash
# Exécuter uniquement la ligne correspondant au processeur du poste.
# Intel :
printf 'options kvm_intel nested=1\n' | sudo tee /etc/modprobe.d/tp5-kvm.conf
# AMD, à la place de la ligne Intel :
# printf 'options kvm_amd nested=1\n' | sudo tee /etc/modprobe.d/tp5-kvm.conf
```

Rejouer le contrôle après redémarrage. Ne pas décharger le module KVM pendant
que des VM fonctionnent. Les extensions CPU seront aussi exposées aux Ubuntu
par `--cpu host-passthrough` lors de leur création.

### Créer les réseaux de management et de transport

L'exemple utilise `192.168.240.0/24` pour le management. Vérifier avec `ip route`
et les réseaux Libvirt existants que ce préfixe n'est pas déjà utilisé, notamment
par un VPN. En cas de conflit, choisir un autre /24 privé et adapter toutes les
adresses de management du guide. Le transport et les données restent inchangés.
Vérifier aussi que `tp5-mgmt`, `tp5-underlay`, `virbr-tp5m` et `virbr-tp5u`
ne désignent pas des ressources existantes ; ne pas les remplacer.

Créer ces deux fichiers dans un dossier de travail sur le poste physique :

```bash
mkdir -p "$HOME/tp5"
cd "$HOME/tp5"
cat > tp5-mgmt.xml <<'XML'
<network>
  <name>tp5-mgmt</name>
  <forward mode='nat'/>
  <bridge name='virbr-tp5m'/>
  <ip address='192.168.240.1' netmask='255.255.255.0'>
    <dhcp>
      <range start='192.168.240.10' end='192.168.240.200'/>
      <host mac='52:54:00:fb:05:01' ip='192.168.240.11'/>
      <host mac='52:54:00:fb:05:02' ip='192.168.240.12'/>
      <host mac='52:54:00:fb:06:01' ip='192.168.240.21'/>
      <host mac='52:54:00:fb:06:02' ip='192.168.240.22'/>
    </dhcp>
  </ip>
</network>
XML
cat > tp5-underlay.xml <<'XML'
<network>
  <name>tp5-underlay</name>
  <bridge name='virbr-tp5u'/>
</network>
XML
sudo virsh -c qemu:///system net-define tp5-mgmt.xml
sudo virsh -c qemu:///system net-define tp5-underlay.xml
sudo virsh -c qemu:///system net-start tp5-mgmt
sudo virsh -c qemu:///system net-start tp5-underlay
```

Le premier réseau fournit DHCP, DNS et une sortie NAT vers les dépôts. Le second
n'a ni adresse IP sur le poste physique ni sortie NAT : il relie seulement les
cartes de transport des deux Ubuntu. Il n'est pas raccordé à OVS sur le poste.
Les définitions sont conservées ; après un redémarrage du poste, utiliser
`net-start` pour un réseau arrêté, sans refaire `net-define`.

### Installer les deux Ubuntu depuis ISO

Télécharger l'ISO **Ubuntu Server 24.04 LTS amd64** et `SHA256SUMS` depuis
[le site officiel Ubuntu](https://releases.ubuntu.com/24.04/).
Dans le dossier du téléchargement, comparer la sortie de
`sha256sum NOM_ISO.iso` à la ligne du même fichier dans `SHA256SUMS`.
Placer l'ISO vérifiée dans `/var/lib/libvirt/images/` avec des droits de lecture
pour QEMU, par exemple avec `sudo install -m 644 NOM_ISO.iso /var/lib/libvirt/images/`.

Créer A, puis B en remplaçant seulement `tp5_role=1` par `tp5_role=2` :

```bash
tp5_role=1
tp5_host=tp5-host-${tp5_role}
tp5_ubuntu_iso=/var/lib/libvirt/images/ubuntu-24.04.5-live-server-amd64.iso
tp5_host_disk=/var/lib/libvirt/images/${tp5_host}.qcow2
sudo virsh -c qemu:///system list --all
sudo test -r "$tp5_ubuntu_iso"
sudo test ! -e "$tp5_host_disk"
```

Adapter le nom de l'ISO à celui téléchargé. Ne poursuivre que si le domaine et
le disque cibles n'existent pas. Créer les VM l'une après l'autre :

```bash
sudo virt-install --connect qemu:///system \
  --name "$tp5_host" --virt-type kvm --memory 2048 --vcpus 2 \
  --cpu host-passthrough --osinfo ubuntu24.04 \
  --disk "path=$tp5_host_disk,size=12,format=qcow2,bus=virtio" \
  --network "network=tp5-mgmt,model=virtio,mac=52:54:00:fb:05:0${tp5_role}" \
  --network "network=tp5-underlay,model=virtio,mac=52:54:00:fb:07:0${tp5_role}" \
  --cdrom "$tp5_ubuntu_iso" \
  --graphics vnc,listen=127.0.0.1 --noautoconsole
virt-viewer --connect qemu:///system "$tp5_host"
```

Dans chaque installateur : choisir Ubuntu Server sans bureau, le management en
DHCP et laisser la seconde carte sans adresse. Choisir le disque vierge de
12 Gio, avec le partitionnement guidé sans LVM pour ce laboratoire. Créer le
compte `tp5` et un mot de passe, nommer les machines `tp5-host-1` et `tp5-host-2`,
**sélectionner OpenSSH Server**, puis terminer sans ajouter de serveur optionnel.
Ne sélectionner aucun disque du poste physique.

Si l'installateur demande de retirer le média, consulter sur le poste physique
`sudo virsh -c qemu:///system domblklist "$tp5_host"`, puis éjecter le lecteur
qui porte encore l'ISO avec `change-media "$tp5_host" CIBLE_CDROM --eject --live`.
Si sa source vaut déjà `-`, il est vide : ne pas relancer l'éjection. Valider
ensuite la demande de l'installateur. Si le domaine s'arrête à la fin de
l'installation, le démarrer avec `sudo virsh -c qemu:///system start "$tp5_host"`.
Vérifier le démarrage depuis le disque, sans relancer l'installation.

Relever les baux et vérifier les accès depuis le poste physique :

```bash
sudo virsh -c qemu:///system net-dhcp-leases tp5-mgmt
ssh tp5@192.168.240.11
# Dans ce terminal : hostname, puis exit pour revenir au poste physique.
# Vérifier ensuite B : ssh tp5@192.168.240.12
```

Les adresses réservées sont `.11` pour A, `.12` pour B, `.21` pour l'Alpine
cliente et `.22` pour l'Alpine service. Les MAC fixées dans ce guide permettent
de retrouver chaque interface ; les noms Linux peuvent varier.


## Séance 1 — Installer les hôtes

Sur les deux hôtes Ubuntu dédiés, installer les paquets :

```bash
sudo apt update
sudo apt install qemu-kvm qemu-utils libvirt-daemon-system libvirt-clients virtinst \
  openvswitch-switch iproute2 iputils-ping tcpdump python3 netplan.io
sudo systemctl enable --now libvirtd openvswitch-switch
sudo virsh -c qemu:///system list --all
```

Sur une distribution utilisant les démons Libvirt modulaires, activer les services
fournis par l'image plutôt que `libvirtd`. Examiner `virt-host-validate qemu` et
l'accès à `/dev/kvm`. Le démarrage effectif de la VM à l'étape suivante validera
KVM ; la seule présence du périphérique ne suffit pas.

### Préparer les droits Libvirt et les accès SSH

Dans **chaque Ubuntu**, avec le compte créé pendant l'installation :

```bash
sudo systemctl enable --now ssh
sudo usermod -aG libvirt "$USER"
sudo virt-host-validate qemu
```

Fermer la session SSH et en ouvrir une nouvelle, puis vérifier `id` et
`virsh -c qemu:///system list --all` **sans sudo**. Le groupe `libvirt` doit
apparaître. Si SSH réutilise une connexion multiplexée, une nouvelle fenêtre
ne suffit pas forcément : depuis le poste physique, fermer la connexion
persistante concernée avec `ssh -O exit tp5@192.168.240.11` (ou `.12` pour B),
puis se reconnecter. « No ControlPath specified » ou l'absence de socket signifie
qu'aucune connexion persistante n'est à fermer. Pour vérifier directement une
nouvelle session, utiliser `ssh -o ControlPath=none tp5@192.168.240.11`.

Sur le **poste physique**, préparer une clé dédiée pour les consoles distantes.
Si elle existe déjà, la réutiliser ; ne pas l'écraser :

```bash
if [ ! -e "$HOME/.ssh/tp5_ed25519" ]; then
  ssh-keygen -t ed25519 -f "$HOME/.ssh/tp5_ed25519"
fi
ssh-copy-id -i "$HOME/.ssh/tp5_ed25519.pub" tp5@192.168.240.11
ssh-copy-id -i "$HOME/.ssh/tp5_ed25519.pub" tp5@192.168.240.12
virsh --connect "qemu+ssh://tp5@192.168.240.11/system?keyfile=$HOME/.ssh/tp5_ed25519" list --all
virsh --connect "qemu+ssh://tp5@192.168.240.12/system?keyfile=$HOME/.ssh/tp5_ed25519" list --all
```

Si la clé est protégée par une phrase de passe, la charger dans l'agent SSH
avant d'ouvrir la console. Si la session n'a pas d'agent, démarrer d'abord
`ssh-agent` dans ce terminal :

```bash
# Seulement si aucun agent SSH n'est disponible dans cette session :
# eval "$(ssh-agent -s)"
ssh-add "$HOME/.ssh/tp5_ed25519"
```

Les Ubuntu ont besoin d'un serveur SSH, mais pas de bureau graphique.

### Construire le bridge Linux de management

Exécuter cette étape dans la **console de chaque Ubuntu**, ouverte depuis
`virt-viewer --connect qemu:///system tp5-host-1` ou `tp5-host-2` sur le poste
physique. Le déplacement de l'adresse vers le bridge peut interrompre SSH.

Dans Ubuntu, relever `ip -br link`. La carte de management porte la MAC
`52:54:00:fb:05:01` sur A, `52:54:00:fb:05:02` sur B. La carte de transport
porte respectivement `52:54:00:fb:07:01` ou `52:54:00:fb:07:02`.
L'exemple suppose que la carte de management s'appelle `enp1s0` : adapter ce nom
aux **deux endroits** du YAML s'il diffère.

Sur ces Ubuntu fraîchement installés et dédiés au TP, sauvegarder puis retirer
les fichiers Netplan de l'installateur, pour éviter deux configurations de la
même interface. Effectuer cette opération une seule fois :

```bash
sudo mkdir -p /root/tp5-netplan-original
sudo cp -a /etc/netplan/. /root/tp5-netplan-original/
for tp5_file in /etc/netplan/*.yaml; do
  [ -f "$tp5_file" ] || continue
  sudo mv "$tp5_file" "$tp5_file.before-tp5"
done
```

Créer `/etc/netplan/50-tp5-management.yaml` sur A avec ce contenu. Sur B,
remplacer la MAC du bridge par `52:54:00:fb:05:02` :

```yaml
network:
  version: 2
  ethernets:
    enp1s0:
      dhcp4: false
  bridges:
    br-mgmt:
      interfaces: [enp1s0]
      macaddress: "52:54:00:fb:05:01"
      dhcp4: true
      parameters:
        stp: false
        forward-delay: 0
```

```bash
sudo chmod 600 /etc/netplan/50-tp5-management.yaml
sudo netplan generate
sudo netplan apply
ip -br addr
ip route
getent hosts dl-cdn.alpinelinux.org
```

L'adresse `.11` ou `.12` doit être sur `br-mgmt`, avec la route par défaut via
`192.168.240.1`. La carte membre ne porte plus cette adresse. Vérifier de nouveau
SSH depuis le poste physique avant de poursuivre. Le transport n'est pas
configuré dans ce fichier : il reçoit sa configuration dans la section suivante.
Le DHCP des invités traversera ce bridge vers le réseau `tp5-mgmt` du poste.

### Copier les outils du laboratoire

Sur le **poste physique**, se placer dans le dossier des supports qui contient
`tps/lab/ovs_vxlan/check.sh` et le binaire `tp5-incident`, puis les transférer :

```bash
for tp5_ip in 192.168.240.11 192.168.240.12; do
  ssh -i "$HOME/.ssh/tp5_ed25519" "tp5@$tp5_ip" 'mkdir -p ~/tps/lab/ovs_vxlan'
  scp -i "$HOME/.ssh/tp5_ed25519" tps/lab/ovs_vxlan/check.sh \
    tps/lab/ovs_vxlan/tp5-incident "tp5@$tp5_ip:tps/lab/ovs_vxlan/"
done
```

Dans chaque Ubuntu, `cd ~/tps/lab` permet ensuite d'utiliser les commandes
`sudo bash ovs_vxlan/check.sh ...` du guide. Le script est fourni avec les
supports ; les disques de VM restent à créer et les systèmes à installer.


## Séance 1 — Configurer le transport et OVS

Relever avec `ip -br link` le nom de l'interface dédiée au transport. Le comparer
aux MAC relevées lors de la création des Ubuntu ; ne pas modifier la NIC de management. Sur chaque hôte,
créer `/etc/netplan/60-tp5-underlay.yaml` avec droits 600. Exemple A : remplacer
`NOM_INTERFACE_TRANSPORT` par le nom réel, puis `.1` par `.2` sur B.

```yaml
network:
  version: 2
  ethernets:
    NOM_INTERFACE_TRANSPORT:
      dhcp4: false
      dhcp6: false
      accept-ra: false
      link-local: []
      addresses: [192.0.2.1/24]
      mtu: 1500
```

Vérifier qu'aucun autre fichier ne configure également cette interface. Conserver
intacte la configuration du management. Appliquer depuis la console :

```bash
sudo netplan generate
sudo netplan apply
ip -br addr
ip route get 192.0.2.2
ping -c 3 -I 192.0.2.1 192.0.2.2
```

Sur B, inverser les adresses. L'adressage est persistant, sans passerelle sur le
transport. Si un filtrage empêche le test, identifier la règle concernée et
prévoir une autorisation ciblée, sans effacer la politique existante.

Sur chaque hôte, vérifier que les noms du tableau ne désignent aucun laboratoire
existant. Créer une fois le bridge de données ; ne lui donner aucune adresse IP
et ne pas y attacher la carte de transport de l'Ubuntu : OVS utilise la pile IP de
l'hôte pour transporter VXLAN.

```bash
sudo ovs-vsctl add-br br-tp5
sudo ovs-vsctl set-fail-mode br-tp5 standalone
sudo ip link set br-tp5 up
sudo ovs-ofctl dump-flows br-tp5
```

Le bridge doit avoir sa règle de commutation `actions=NORMAL`, sans contrôleur ni
règle de filtrage expérimentale. Le TP porte sur OVS/VXLAN, pas sur le déploiement
d'un contrôleur SDN ou de BGP EVPN.

## Séance 1 — Créer et raccorder les VM

Installer une VM Alpine sur chaque hôte Ubuntu, sur un disque vierge.
Le bridge Linux `br-mgmt` préparé précédemment est indépendant de `br-tp5`.
Télécharger l'ISO **Virtual x86_64** et son fichier SHA256 depuis les
[téléchargements officiels Alpine](https://alpinelinux.org/downloads/).
Vérifier la somme avec `sha256sum -c NOM_ISO.iso.sha256`, puis placer l'ISO
sur chaque hôte Ubuntu dans `/var/lib/libvirt/images/` avec lecture autorisée
pour QEMU. Le même média d'installation peut servir aux deux installations.

Sur A, adapter le nom du fichier ISO ; sur B, choisir `tp5_vm=tp5-service`
et la MAC de management se terminant par `02` :

```bash
tp5_vm=tp5-client
tp5_iso=/var/lib/libvirt/images/alpine-virt-VERSION-x86_64.iso
tp5_mgmt_bridge=br-mgmt
tp5_mgmt_mac=52:54:00:fb:06:01  # Sur B : 52:54:00:fb:06:02
tp5_disk=/var/lib/libvirt/images/${tp5_vm}.qcow2
sudo virsh -c qemu:///system list --all
ip link show "$tp5_mgmt_bridge"
sudo test -r "$tp5_iso"
sudo test ! -e "$tp5_disk"
```

Ne continuer que si le domaine et le disque cibles n'existent pas.
Créer le disque et démarrer sur le média d'installation :

```bash
sudo test ! -e "$tp5_disk" && sudo qemu-img create -f qcow2 "$tp5_disk" 2G
sudo virt-install --connect qemu:///system \
  --name "$tp5_vm" --virt-type kvm --memory 512 --vcpus 1 \
  --osinfo generic --cdrom "$tp5_iso" \
  --disk "path=$tp5_disk,format=qcow2,bus=virtio" \
  --network "bridge=$tp5_mgmt_bridge,model=virtio,mac=$tp5_mgmt_mac" \
  --graphics vnc,listen=127.0.0.1 --noautoconsole
```

Depuis le **poste physique**, ouvrir la console avec virt-manager connecté à
l'hôte Ubuntu via SSH (`qemu+ssh://COMPTE@IP_UBUNTU/system`), ou avec :

```bash
virt-viewer --connect "qemu+ssh://tp5@192.168.240.11/system?keyfile=$HOME/.ssh/tp5_ed25519" tp5-client
# Sur B : adresse 192.168.240.12 et domaine tp5-service.
```

Adapter le compte, l'adresse de l'hôte et le domaine pour B. Ce compte doit
pouvoir administrer Libvirt sur Ubuntu (appartenance au groupe `libvirt`, puis
nouvelle connexion). Le poste physique nécessite virt-manager ou virt-viewer ;
aucun bureau n'est installé dans les VM Ubuntu ou Alpine. La console VNC reste
locale à Ubuntu et est transportée via SSH.

Dans la console Alpine, ouvrir la session live `root`, puis lancer
`setup-alpine`. Suivre la [procédure officielle](https://docs.alpinelinux.org/user-handbook/0.1a/Installing/setup_alpine.html) :

- choisir le clavier, un nom distinct (`tp5-client` ou `tp5-service`) et un mot
  de passe root ;
- configurer la seule interface présente, celle de management, en DHCP ;
- choisir un miroir accessible, créer le compte utilisateur `tp5` avec un mot
  de passe et sélectionner OpenSSH pour le management ;
- sélectionner **uniquement le disque invité vierge `/dev/vda` de 2 Gio** et le
  mode **`sys`** pour installer durablement le système. Vérifier la cible avant
  de confirmer son effacement.

Arrêter Alpine avec `poweroff`. Sur son hôte Ubuntu, vérifier l'arrêt et lire
la liste des disques :

```bash
sudo virsh -c qemu:///system domstate "$tp5_vm"
sudo virsh -c qemu:///system domblklist "$tp5_vm" --inactive
```

Attendre l'état `shut off`. Si la colonne **Source** du lecteur CD-ROM vaut
`-`, le lecteur est déjà vide : `virt-install` a retiré le média de la définition
persistante. **Ne pas exécuter l'éjection dans ce cas.** Si une ISO figure encore
dans cette colonne, remplacer `CIBLE_CDROM` par la cible du lecteur (par exemple
`hda`), jamais par le disque `vda`, puis exécuter :

```bash
# Seulement si le lecteur contient encore une ISO :
sudo virsh -c qemu:///system change-media "$tp5_vm" CIBLE_CDROM --eject --config
```

Réduire ensuite la mémoire courante prévue au démarrage et démarrer l'invité :

```bash
sudo virsh -c qemu:///system setmem "$tp5_vm" 256M --config
sudo virsh -c qemu:///system start "$tp5_vm"
```

Cette commande conserve une mémoire maximale de 512 Mio : le démarrage peut
utiliser cette limite avant que le ballooning ramène la mémoire courante à
256 Mio. Le profil testé est donc de 256 Mio en fonctionnement, avec une
allocation initiale pouvant atteindre 512 Mio ; ce n'est pas un plafond strict.
Après démarrage complet, vérifier `free -m` dans Alpine et
`sudo virsh -c qemu:///system dominfo "$tp5_vm"` dans Ubuntu.

Vérifier le démarrage sans ISO, la conservation du nom et des comptes, la
racine sur disque avec `mount`, le DHCP et l'accès aux dépôts. Conserver les
identifiants choisis ; aucune connexion root SSH par mot de passe n'est requise.
Depuis le poste physique, tester `ssh tp5@192.168.240.21` pour le client et
`ssh tp5@192.168.240.22` pour le service, avec le mot de passe choisi. Dans la
session Alpine, `su -` permet de devenir root avec son mot de passe distinct.
Si l'adresse manque, consulter les baux de `tp5-mgmt` sur le poste physique et
la console de l'invité. Une console série n'est pas supposée préconfigurée.


Avant d'ajouter la NIC de données, lire `virsh domiflist` et `virsh dumpxml` pour
vérifier que seule la NIC de management est présente.
Sur A, créer `tp5-data.xml` :

```xml
<interface type='bridge'>
  <mac address='52:54:00:05:00:01'/>
  <source bridge='br-tp5'/>
  <virtualport type='openvswitch'/>
  <model type='virtio'/>
  <mtu size='1450'/>
</interface>
```

Sur B, utiliser la MAC `52:54:00:05:00:02`. Attacher une seule fois à la VM active :

```bash
# Hôte A ; remplacer le domaine par tp5-service sur B.
sudo virsh -c qemu:///system attach-device tp5-client tp5-data.xml --live --config
sudo virsh -c qemu:///system domiflist tp5-client
sudo ovs-vsctl list-ports br-tp5
```

Libvirt crée le tap, dont le nom réel est relevé avec `domiflist` ; ne pas supposer
`vnet0`. Conserver l'XML dans les preuves de préparation. `--live --config` applique
le raccordement à la VM active et à sa définition persistante.

## Séance 1 — Configurer les invités et le service

Les commandes de cette section s'exécutent **dans les invités Alpine**, pas sur
les hôtes Ubuntu. Dans Alpine, ouvrir une console root avec `su -` et le mot de
passe choisi à l’installation ; `sudo` n'est pas supposé installé. Les commandes hôtes des autres
sections conservent leur préfixe `sudo`.

Dans chaque invité, installer les outils via le réseau de management :

```sh
su -
apk add python3 curl iproute2 iputils openssh
ip -br link
```

Le paquet `iputils` fournit notamment le ping avec l'option `-M do` utilisée
pour tester la MTU ; ne pas se contenter des options réduites du ping BusyBox.
Conserver la configuration SSH et les comptes de management créés à l’installation.

Identifier la NIC de données par sa MAC : `52:54:00:05:00:01` sur le client et
`52:54:00:05:00:02` sur le service. **`eth1` ci-dessous est un exemple**, à remplacer
par le nom trouvé avec `ip -br link`. Ne pas identifier les NIC uniquement par
leur ordre. Sauvegarder `/etc/network/interfaces`, conserver ses lignes de
loopback et de management, puis ajouter une seule section statique pour la NIC
de données. Exemple client, si la MAC de données correspond bien à `eth1` :

```text
auto eth1
iface eth1 inet static
    address 10.110.0.1/24
    mtu 1450
```

Sur le service, utiliser `10.110.0.2/24`. Ne pas ajouter de ligne `gateway` ni de
DHCP à cette interface. Si une section existe déjà pour elle, la modifier au
lieu de la dupliquer. Le management DHCP reste inchangé sur son autre interface.
Activer uniquement la NIC de données depuis la console :

```sh
# Dans l'invité Alpine, en root ; adapter eth1 au nom identifié.
cp -p /etc/network/interfaces /etc/network/interfaces.tp5-backup
# Éditer ensuite /etc/network/interfaces comme décrit ci-dessus.
ifup eth1
ip -br addr
ip route
ip route get 10.110.0.2
```

Si la NIC était déjà configurée, appliquer sa modification avec `ifdown eth1`
puis `ifup eth1`, toujours après vérification de sa MAC. Sur le service, tester
la route vers `10.110.0.1`. La route doit être directe par la NIC de données,
avec l'adresse source de données, sans passerelle ni interface de management.
La NIC de management ne doit avoir aucune adresse `10.110.0.0/24`.
Le fichier `/etc/network/interfaces` rend cette configuration persistante en
mode `sys` ; Netplan n'est utilisé que sur les hôtes Ubuntu.

Sur `tp5-service`, créer un service HTTP OpenRC lié exclusivement à l'adresse
de données. Le compte et le groupe système `nobody` doivent exister (`id nobody`).
Exécuter en root dans Alpine :

```sh
mkdir -p /srv/tp5-http
chmod 755 /srv/tp5-http
printf 'TP5 : service atteint par le réseau de données\n' > /srv/tp5-http/index.html
chmod 644 /srv/tp5-http/index.html
cat > /etc/init.d/tp5-http <<'SERVICE'
#!/sbin/openrc-run
description="Service HTTP expérimental TP5"
command="/usr/bin/python3"
command_args="-m http.server 8000 --bind 10.110.0.2 --directory /srv/tp5-http"
command_user="nobody:nobody"
command_background=true
pidfile="/run/${RC_SVCNAME}.pid"

depend() {
    need net
}
SERVICE
chmod 755 /etc/init.d/tp5-http
rc-update add tp5-http default
rc-service tp5-http start
rc-service tp5-http status
curl --fail --retry 5 --retry-connrefused --retry-delay 1 \
  --retry-max-time 15 --max-time 5 --noproxy '*' http://10.110.0.2:8000/
```

OpenRC gère le démarrage en arrière-plan et le fichier PID ; `rc-update` inscrit
le service au démarrage. Le processus démarre en arrière-plan : son état
« started » peut précéder l’ouverture du port HTTP. Le premier test ci-dessus
réessaie donc pendant une durée bornée en cas de connexion refusée ; un échec
persistant reste à diagnostiquer. Pour le relancer après une modification, utiliser
`rc-service tp5-http restart`. Alpine n'utilise pas `systemctl` dans ce guide.
Autoriser TCP/8000 depuis `10.110.0.1` et ICMP sur les interfaces de données dans
les éventuels pare-feu invités. Le serveur Python est un outil de laboratoire.

## Séance 1 — Enregistrer le socle sans tunnel

Dans chaque **Ubuntu**, depuis le dossier copié `~/tps/lab`, vérifier le socle :

```bash
cd ~/tps/lab
sudo bash ovs_vxlan/check.sh A
# Sur l'autre hôte : sudo bash ovs_vxlan/check.sh B
```

Le script ne modifie aucune configuration ; il émet deux pings et vérifie l'IP,
la MTU, la route, le bridge et le raccordement réel du tap. Sans argument VNI,
il attend l'absence de tunnel. Il ne valide pas les invités, le filtrage complet
ni les captures : effectuer aussi les contrôles ci-dessous.

Dans `tp5-service`, `curl --fail --max-time 5 --noproxy '*' http://10.110.0.2:8000/`
doit réussir localement. Depuis `tp5-client`, la même commande **doit échouer** :
aucun tunnel ne relie encore les deux bridges. Vérifier également l'échec du
ping distant et l'absence de `vxlan-tp5` dans `ovs-vsctl list-ports br-tp5`.
Si la communication de données réussit déjà, rechercher un chemin parasite ou
un tunnel restant avant de poursuivre.

Enregistrer les domaines et leurs interfaces, l'underlay, la configuration OVS,
les routes invitées, la MTU et les tests local/distant. Conserver les VM et leur
configuration pour la séance suivante. **Ne pas créer de tunnel en séance 1.**

## Séance 2 — Reprendre le socle

Reprendre les accès A/B et aux deux invités. Si les VM ont été arrêtées, les
redémarrer avec `virsh start` ; ne pas les réimporter. Comparer les paramètres à
la référence de fin de séance 1, rejouer les contrôles sans argument VNI et
vérifier le service local. Les échanges de données distants doivent encore échouer.

## Séance 2 — Construire et valider le tunnel

Après avoir choisi votre VNI et prévu le retour arrière, construisez le tunnel.
Exemple pour le VNI `10111` sur A, à adapter à votre choix :

```bash
sudo ovs-vsctl add-port br-tp5 vxlan-tp5 -- set Interface vxlan-tp5 \
  type=vxlan options:local_ip=192.0.2.1 options:remote_ip=192.0.2.2 \
  options:key=10111 options:dst_port=4789
```

Sur B, inverser `local_ip` et `remote_ip`. Vérifier sur A avec
`sudo bash ovs_vxlan/check.sh A 10111` et sur B avec `B 10111`.
Dans les invités :

```bash
# Client
ip route get 10.110.0.2
ping -c 3 10.110.0.2
ping -c 3 -M do -s 1422 10.110.0.2
curl --fail --max-time 5 --noproxy '*' http://10.110.0.2:8000/
# Serveur
ip route get 10.110.0.1
ping -c 3 10.110.0.1
```

1422 octets de données ICMP + 28 octets IPv4/ICMP = 1450 ; cette vérification
complète le ping court. Confirmer l'encapsulation sur l'underlay avec `tcpdump` et
la trame interne sur le tap réel. Ne pas capturer sur `vxlan-tp5` comme s'il
s'agissait d'une interface VXLAN Linux : c'est un port logique OVS.

Exemple hôte A, après remplacement des deux noms par ceux relevés :

```bash
sudo tcpdump -ni NOM_UNDERLAY -vv 'udp port 4789'
sudo tcpdump -ni NOM_TAP -e 'arp or icmp or tcp port 8000'
```

Enregistrez les résultats et la configuration comme référence saine avant
l’incident. Conservez les tunnels pendant le diagnostic.

## Séance 2 — Diagnostic, correction et défense

L'incident peut être déclenché seul, y compris à distance. Après avoir enregistré
la référence saine et vérifié HTTP depuis le client, exécuter **sur Ubuntu B** :

```bash
cd ~/tps/lab/ovs_vxlan
chmod +x tp5-incident
sudo ./tp5-incident inject 10111
```

Remplacer `10111` par votre VNI de référence. Le binaire fourni est statique,
pour Linux x86-64 ; Go n'est pas nécessaire sur les VM. Garder `check.sh` dans
le même dossier. Le programme contrôle le socle local, choisit un seul défaut
réversible et ne révèle pas lequel. Il ne valide pas lui-même le service dans
les invités : constater ensuite l'échec HTTP depuis le client.

Mener le diagnostic à partir du réseau, des captures et de la référence saine,
sans analyser le binaire ni consulter son fichier de récupération. Un exécutable
reste analysable : cette consigne fait partie de l'exercice. Aucun second
opérateur n'est nécessaire pour injecter le défaut ou approuver la correction.

Après votre correction manuelle et les tests de non-régression, exécuter sur B :

```bash
sudo ./tp5-incident restore
```

Cette commande termine la prise en charge : elle annule la modification injectée
si elle subsiste, ou constate qu'elle est déjà corrigée. Elle ne remplace pas les
tests de référence. Elle peut aussi servir de secours après sauvegarde des
observations ; dans ce cas, signaler dans le compte rendu que la restauration
a été assistée. Une seconde injection est refusée tant que l'incident précédent
n'a pas été clôturé. En cas de conflit avec une nouvelle configuration, la
restauration automatique est refusée : conserver le message et comparer à la
référence, sans supprimer les fichiers de récupération.

Traiter l'incident selon le sujet :
confronter les hypothèses aux observations, appliquer une correction minimale
et vérifier la non-régression, puis défendre vos choix et vos preuves. Ne pas réinstaller les VM ni reconstruire les bridges
pour effacer l'incident. Préserver le VNI de référence et distinguer le retour à
l'état sain du retour au socle sans tunnel.

## Retour arrière après validation

Pour revenir volontairement au socle sans tunnel, après sauvegarde des preuves
et à la fin de la manipulation, supprimez **seulement les deux ports tunnel**,
un sur chaque hôte :

```bash
sudo ovs-vsctl del-port br-tp5 vxlan-tp5
```

Les pings underlay doivent encore réussir ; le HTTP entre VM doit échouer.
Contrôler localement le service sur B : cet échec est alors expliqué par
l'absence de tunnel, pas par un serveur arrêté. Ce retour au socle ne remplace
pas la correction minimale et la validation attendues pendant le diagnostic.

## Exploitation et limites

Ne pas recréer le bridge pendant un diagnostic. Sauvegarder les preuves avant nettoyage. À la fin du TP, supprimer
uniquement `vxlan-tp5` sur chaque hôte ; conserver VM, taps et management pour la
prochaine utilisation. Suivez les consignes de fin de séance pour l'arrêt des VM.

Si KVM/OVS ou les deux hôtes ne sont pas disponibles, reporter cette manipulation
ou fournir des preuves enregistrées en les étiquetant comme telles.
Une virtualisation imbriquée ne démontre pas la
résilience de deux machines physiques.

Références : [création de VM avec virt-install](https://github.com/virt-manager/virt-manager/blob/main/man/virt-install.rst),
[configuration persistante Netplan des hôtes](https://netplan.readthedocs.io/en/stable/examples/),
[installation sur disque Alpine](https://docs.alpinelinux.org/user-handbook/0.1a/Installing/manual.html),
[configuration réseau Alpine](https://github.com/alpinelinux/alpine-conf/blob/master/doc/setup-interfaces.8.scd),
[paquets iputils Alpine](https://pkgs.alpinelinux.org/packages?name=iputils),
[services OpenRC](https://github.com/OpenRC/openrc/blob/master/service-script-guide.md),
[raccordement Libvirt/OVS](https://docs.openvswitch.org/en/latest/howto/libvirt/),
[XML des interfaces Libvirt](https://libvirt.org/formatdomain.html#bridge-to-lan),
[tunnels OVS](https://docs.openvswitch.org/en/latest/howto/tunneling/) et
[options de tunnel OVS](https://www.openvswitch.org/support/dist-docs/ovs-vswitchd.conf.db.5.html).

Vérification du kit : syntaxe et cas simulés du script de contrôle local testés dans le
dépôt. La recette a aussi été exécutée le 3 décembre 2026 avec deux hôtes Ubuntu
virtualisés sous KVM et deux invités Alpine de 256 Mio : connectivité, HTTP, MTU,
pannes VNI et underlay, réparations et persistance après redémarrage validées.
Voir le [compte rendu et les traces](validation-2026-12-03/rapport.txt).
Cette première validation utilisait un disque Alpine préinstallé. Un second
[essai depuis les ISO sur disques vierges](validation-iso-2026-12-03/rapport.txt)
a validé les installations Ubuntu et Alpine, la reprise entre séances, VXLAN,
le diagnostic et le retour arrière. Il a aussi identifié des étapes de
préparation insuffisamment détaillées et une éjection d’ISO parfois inutile :
la faisabilité technique est établie sur la machine testée. Les compléments de
préparation, les accès, le transfert du script et le cas du lecteur déjà vide
sont désormais intégrés ci-dessus. Les exemples utilisent des noms de ressources
et un sous-réseau de management propres au guide ; le compte rendu conserve
les valeurs exactes de l'essai. La procédure graphique Ubuntu et les commandes
rééditées n'ont pas fait l'objet d'une nouvelle installation complète.

Sur le poste physique, depuis le dossier des supports contenant `tps/`,
rejouer les contrôles sans toucher au réseau :

```bash
bash -n tps/lab/ovs_vxlan/check.sh
python3 tps/lab/ovs_vxlan/test_check.py
```

Ces tests simulent les réponses des outils pour le socle, les deux rôles, une
incohérence de VNI et une panne underlay ; ils ne remplacent pas la recette réelle.
