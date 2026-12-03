#!/usr/bin/env bash
# Contrôle local en lecture seule ; ping génère uniquement du trafic de test.
set -euo pipefail
if [[ $# -lt 1 || $# -gt 2 || ! $1 =~ ^[AB]$ ]]; then
    echo "Usage: sudo bash $0 A|B [VNI entre 10111 et 10119]" >&2
    echo "Sans VNI : vérifier le socle sans tunnel. Avec VNI : vérifier le tunnel." >&2
    exit 2
fi
if [[ $# -eq 2 && ! $2 =~ ^1011[1-9]$ ]]; then
    echo 'VNI attendu : 10111 à 10119.' >&2
    exit 2
fi
for tool in python3 ip ping ovs-vsctl ovs-ofctl virsh; do
    command -v "$tool" >/dev/null || { echo "Outil absent : $tool" >&2; exit 1; }
done
python3 - "$1" "${2:-}" <<'PY'
import json
import subprocess
import sys
import xml.etree.ElementTree as ET

role, vni = sys.argv[1:]
local, remote, domain = ('192.0.2.1', '192.0.2.2', 'tp5-client') if role == 'A' else ('192.0.2.2', '192.0.2.1', 'tp5-service')

def run(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT).strip()

def require(ok, message):
    if not ok:
        raise ValueError(message)
    print('OK — ' + message)

def ovs(*args):
    return run('ovs-vsctl', '--timeout=5', *args)

try:
    addresses = json.loads(run('ip', '-j', 'address', 'show'))
    links = [link for link in addresses if any(a.get('local') == local and a.get('prefixlen') == 24 for a in link.get('addr_info', []))]
    require(len(links) == 1, f'adresse underlay {local}/24 présente sur une seule interface')
    underlay = links[0]
    require(underlay['mtu'] == 1500 and 'UP' in underlay['flags'], 'interface underlay UP, MTU 1500')
    route = json.loads(run('ip', '-j', 'route', 'get', remote, 'from', local))[0]
    require(route.get('dev') == underlay['ifname'], 'route vers le pair par l’interface underlay attendue')
    run('ping', '-n', '-c', '2', '-W', '1', '-I', local, remote)
    print('OK — ping underlay vers le pair')
    ovs('br-exists', 'br-tp5')
    require(ovs('get-fail-mode', 'br-tp5') == 'standalone', 'bridge br-tp5 en mode standalone')
    require(not ovs('get-controller', 'br-tp5'), 'aucun contrôleur sur br-tp5')
    require('actions=NORMAL' in run('ovs-ofctl', 'dump-flows', 'br-tp5'), 'règle de commutation NORMAL présente (inspecter aussi les éventuelles autres règles)')
    dom = ET.fromstring(run('virsh', '-c', 'qemu:///system', 'dumpxml', domain))
    require(dom.get('id') is not None, f'VM {domain} active')
    data = [nic for nic in dom.findall('./devices/interface') if nic.find('source') is not None and nic.find('source').get('bridge') == 'br-tp5']
    require(len(data) == 1, 'une interface de données Libvirt sur br-tp5')
    nic = data[0]
    require(nic.find('virtualport') is not None and nic.find('virtualport').get('type') == 'openvswitch', 'interface déclarée avec virtualport openvswitch')
    tap = nic.find('target').get('dev')
    require(ovs('port-to-br', tap) == 'br-tp5', f'tap {tap} effectivement attaché au bridge')
    require(int(ovs('get', 'Interface', tap, 'ofport')) > 0, 'port OpenFlow du tap valide')
    require(ovs('get', 'Interface', tap, 'error') == '[]', 'tap sans erreur OVS')
    ports = set(ovs('list-ports', 'br-tp5').splitlines())
    require(ports == ({tap, 'vxlan-tp5'} if vni else {tap}), 'seuls les ports attendus sont présents sur le bridge dédié')
    if vni:
        require(ovs('get', 'Interface', 'vxlan-tp5', 'type').strip('"') == 'vxlan', 'port vxlan-tp5 de type vxlan')
        for key, value in {'local_ip': local, 'remote_ip': remote, 'key': vni, 'dst_port': '4789'}.items():
            require(ovs('get', 'Interface', 'vxlan-tp5', 'options:' + key).strip('"') == value, 'option VXLAN ' + key + '=' + value)
        require(int(ovs('get', 'Interface', 'vxlan-tp5', 'ofport')) > 0, 'port OpenFlow VXLAN valide')
        require(ovs('get', 'Interface', 'vxlan-tp5', 'error') == '[]', 'tunnel sans erreur OVS')
    print('Contrôle local terminé. Répéter sur l’autre hôte ; ce script ne valide pas les invités.')
    print('Dans les VM : vérifier adresse/MTU 1450, route directe par la NIC données, ping dans les deux sens et HTTP client → 10.110.0.2:8000.')
    print('Compléter avec les captures tap/underlay et les tests MTU décrits dans le guide.')
except (subprocess.CalledProcessError, ValueError, KeyError, AttributeError, IndexError, ET.ParseError) as error:
    print('ÉCHEC — ' + str(error), file=sys.stderr)
    if isinstance(error, subprocess.CalledProcessError):
        print(error.output, file=sys.stderr)
    sys.exit(1)
PY
