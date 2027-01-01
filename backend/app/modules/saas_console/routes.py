"""Serve only sealed local assets, never arbitrary paths or sessions."""
from pathlib import Path
from flask import Blueprint, abort, send_file
from app.modules.saas_console.service import enabled

console_bp = Blueprint('saas_console', __name__)
ASSETS = Path(__file__).resolve().parent / 'assets'


@console_bp.before_request
def gate():
    if not enabled():
        abort(404)


@console_bp.after_request
def protect(response):
    response.headers.update({
        'Cache-Control': 'no-store, private', 'Pragma': 'no-cache',
        'Content-Security-Policy': "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
        'X-Content-Type-Options': 'nosniff', 'X-Frame-Options': 'DENY',
        'Referrer-Policy': 'no-referrer',
    })
    return response


@console_bp.get('/saas/organization')
@console_bp.get('/saas/provider')
def shell():
    return send_file(ASSETS / 'index.html', mimetype='text/html', conditional=False)


@console_bp.get('/saas/console-assets/<string:name>')
def asset(name):
    types = {'console.css': 'text/css', 'console.js': 'text/javascript'}
    if name not in types:
        abort(404)
    return send_file(ASSETS / name, mimetype=types[name], conditional=False)
