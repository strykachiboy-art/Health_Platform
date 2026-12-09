"""Explicit synthetic/private LAN transport configuration, never a production switch."""
from dataclasses import dataclass,field
import ipaddress
import base64
import hmac
import secrets
import time
from urllib.parse import urlsplit
from app.modules.chat.services.media_operational_policy import staged_enabled

_PRIVATE=tuple(ipaddress.ip_network(s) for s in ('10.0.0.0/8','172.16.0.0/12','192.168.0.0/16'))


def private_ipv4(value):
    if not isinstance(value,str):raise ValueError('LAN address required')
    addr=ipaddress.IPv4Address(value)
    if not any(addr in n for n in _PRIVATE):raise ValueError('RFC1918 address required')
    if addr.packed[-1] in (0,255):raise ValueError('Unicast address required')
    return str(addr)


@dataclass(frozen=True)
class Transport:
    mode: str='server'
    args: tuple=()
    turn_url: str|None=None
    turn_secret: str|None=field(default=None,repr=False)

    @property
    def scope(self):return 'staged_private_lan' if self.mode=='server-lan' else 'staged_loopback_only'

    def ice_servers(self,admission,claims):
        if self.turn_url is None:return []
        expires=min(int(time.time())+120,int(claims['exp']),int(time.time())+admission.remaining)
        if expires<=time.time():raise ValueError('TURN credential expired')
        # Standard coturn REST credentials. Not an application room credential;
        # allocation lifetime can outlast issuance expiry, but SFU leases do not.
        username=f'{expires}:{admission.clinic_id}-{admission.user_id}-{admission.session_id}-{secrets.token_hex(8)}'
        password=base64.b64encode(hmac.digest(self.turn_secret.encode(),username.encode(),'sha1')).decode()
        return [{'urls':[self.turn_url],'username':username,'credential':password}]


def config(app):
    if app.config.get('CHAT_MEDIA_LAN_STAGED_ENABLED') is not True:
        return Transport()
    if not staged_enabled(app, 'CHAT_MEDIA_STAGED_ENABLED'):
        raise RuntimeError('Staged LAN unavailable')
    bind=private_ipv4(app.config.get('CHAT_MEDIA_LAN_BIND_IPV4'))
    raw=app.config.get('CHAT_MEDIA_LAN_PEER_IPV4')
    if not isinstance(raw,(list,tuple)) or not 1<=len(raw)<=8:
        raise ValueError('Explicit peer allowlist required')
    peers=tuple(private_ipv4(x) for x in raw)
    if len(set(peers))!=len(peers):raise ValueError('Duplicate peer addresses')
    url=app.config.get('CHAT_MEDIA_LAN_TURN_URL');secret=app.config.get('CHAT_MEDIA_LAN_TURN_SECRET')
    if url is not None or secret is not None:
        # Only operator-owned, private IPv4 TURN. No arbitrary client relay target.
        if not isinstance(url,str) or not url.startswith('turn:') or not isinstance(secret,str) or len(secret)<32 or len(set(secret))<16:
            raise ValueError('Invalid staged TURN configuration')
        parsed=urlsplit('turn://'+url[5:]);host=private_ipv4(parsed.hostname)
        if parsed.username or parsed.password or parsed.path or parsed.fragment or parsed.query not in ('','transport=udp','transport=tcp') or host not in peers or parsed.port is None or not 1<=parsed.port<=65535:
            raise ValueError('Invalid staged TURN destination')
    return Transport('server-lan',(bind,','.join(peers)),url,secret)
