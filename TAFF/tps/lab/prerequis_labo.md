# Prerequis labo

## Machine conseillee

Profil général des maquettes Linux. Pour le TP5, utiliser le profil allégé
Alpine et la répartition des hôtes décrits dans sa section dédiée ci-dessous.

- VM Linux recente, de preference Debian/Ubuntu/Fedora.
- 2 CPU, 4 Go RAM minimum.
- Acces root ou sudo.
- Connexion Internet seulement pour installer les paquets au debut.

## Paquets utiles

Debian/Ubuntu :

```bash
sudo apt update
sudo apt install -y iproute2 iputils-ping nftables conntrack tcpdump dnsmasq-base wireguard-tools python3
```

Fedora :

```bash
sudo dnf install -y iproute iputils nftables conntrack-tools tcpdump dnsmasq wireguard-tools python3
```

Optionnel :

```bash
sudo apt install -y frr prometheus grafana
sudo dnf install -y frr prometheus grafana
```

## Complément pour le TP3 uniquement

Installer avant la séance, dans la VM de laboratoire (en plus du socle ci-dessus) :

```bash
sudo apt install -y snmp snmpd softflowd nfdump iperf3
```

Sur Fedora, les noms et disponibilités des paquets de flux dépendent des dépôts :
préparer une image contenant `net-snmp`, `net-snmp-utils`, `softflowd`, `nfdump`
et `iperf3`, puis vérifier les exécutables ci-dessous. L'image Debian/Ubuntu est
le chemin de préparation documenté pour ce TP.

```bash
command -v snmpd snmpget snmpwalk softflowd nfcapd nfdump iperf3 tc
```

Les paquets sont nécessaires au **TP3 seulement** ; ils ne changent pas les
prérequis des TP1/TP2. Leurs éventuels services système ne sont pas utilisés
par la maquette. Le TP3 lance ses propres instances dans les namespaces `tp3_*`,
sans modifier `/etc/snmp`, les routes de l'hôte ou le filtrage des autres TP.

## Préparation distincte pour le TP5

Le TP5 se déroule en **deux séances**, sur **une seule machine physique par
binôme**. Deux VM Ubuntu Server sans bureau représentent les hôtes A et B ;
chacune héberge un invité Alpine. Vérifier KVM imbriqué et l'exposition des
extensions CPU dans les deux VM Ubuntu avant de commencer.

**Aucune image de VM préconfigurée n'est fournie.** Les étudiants téléchargent
les ISO officielles, installent Ubuntu, puis installent chaque Alpine sur un
disque vierge en mode `sys`. Prévoir un accès aux téléchargements et aux dépôts.
Le poste physique dispose d'une console Libvirt (virt-manager ou virt-viewer) ;
les VM Ubuntu n'ont pas besoin de bureau. Préparer deux réseaux virtuels
séparés, management avec DHCP et accès aux dépôts, et transport isolé. Le bridge
Linux de management de chaque Ubuntu doit aussi desservir son invité Alpine.

Profil par Ubuntu : 2 vCPU, 2 Gio de RAM, disque de 12 Gio au moins. Profil par
Alpine : 1 vCPU, disque QCOW2 de 2 Gio, 512 Mio pendant l'installation puis
256 Mio. La mémoire Alpine est comprise dans celle de son hôte Ubuntu.
La machine physique doit garder assez de mémoire pour son propre système en
plus des 4 Gio alloués aux deux Ubuntu. Qualifier ce profil sur le matériel réel.

**Séance 1 :** installation des systèmes, KVM/Libvirt/OVS et virt-install,
management, underlay persistant, disques invités, interfaces OVS et HTTP.
Enregistrer un socle local fonctionnel **sans tunnel**.
**Séance 2 :** reprise du socle, construction du tunnel, validation de la
référence, diagnostic de l'incident et démonstration de la restauration.
Le [guide OVS/VXLAN](ovs_vxlan/README.md) détaille les étapes et les contrôles.

## Préparation distincte pour le TP6

Le TP6 requiert un hôte KVM/Libvirt/OVS et le
[kit Terraform/cloud-init/Ansible](libvirt_ovs/automation/README.md).
Terraform et le provider Libvirt **0.8.3** doivent être préchargés et verrouillés,
Ansible disponible sur le poste de contrôle, cloud-init présent dans l'image
Ubuntu préparée avec Python 3, SSH et les outils de test. Le réseau de management,
les réservations DHCP, le pool, l'image et le bridge OVS sont préparés avant la
séance. Les dépendances Terraform/Ansible ne sont pas requises par les TP1–TP5.
KVM/Libvirt/OVS est également nécessaire au TP5, sur des instances distinctes.
Ne pas utiliser les procédures de reset des autres TP pour le TP6.

## Verification

```bash
ip -V
nft --version
conntrack -V
dnsmasq --version
python3 --version
wg --version
```

WireGuard est requis pour les manipulations du TP2 et optionnel pour les autres TP. Si `wg` est absent, utiliser les données VPN de `../../jeux_donnees/02_jeux_de_donnees.md` pour une analyse documentaire ; déclarer les essais non réalisés. Ce repli ne valide pas les manipulations du TP2.

## Regles d'exploitation

- Pour les maquettes TP1/TP2 uniquement, utiliser leur reset commun avant de changer de topologie.
- Pour le TP5 VM/OVS, suivre exclusivement le nettoyage ciblé du guide `ovs_vxlan/README.md`.
- Pour le TP3, utiliser exclusivement `sudo python3 supervision/lab.py reset --results tp3-resultats` ; ne pas lancer le reset commun. Les mesures sont conservées.
- Ne pas executer ces scripts sur une machine de production.
- Lire les scripts avant execution si la VM contient d'autres labs reseau.
