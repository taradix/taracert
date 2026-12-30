TaraCert
========

.. image:: https://github.com/taradix/taracert/actions/workflows/test.yml/badge.svg
   :target: https://github.com/taradix/taracert/actions/workflows/test.yml
   :alt: Test

TLS certificate management.

Provides a parameterized Let's Encrypt renewal loop, a self-signed
bootstrap for dev, and a SIGHUP-based reload mechanism for dependent
services.

Usage
-----

Add as a git submodule at ``./taracert`` in the consuming project:

.. code-block:: sh

   git submodule add git@github.com:taradix/taracert.git taracert

Include the shared compose fragment in the project's ``compose.yml``:

.. code-block:: yaml

   include:
     - path: ./taracert/compose.yml

   services:
     nginx:
       depends_on:
         certbot:
           condition: service_healthy
       # ...

Set the project's ``.env``:

.. code-block::

   SERVER_HOSTNAME=chat.taram.ca

``COMPOSE_PROJECT_NAME`` is set automatically by docker compose (defaults to the
project directory name); it's used only for certbot's network alias,
``<COMPOSE_PROJECT_NAME>-certbot``.

First certificate
-----------------

The certbot loop only renews, so issue the first certificate by hand,
before the project's first deploy. Certbot is healthy once the deploy hook
has written ``live/fullchain.pem``, so issue it with the hook.

On a new host, while nothing listens on port 80 yet:

.. code-block:: sh

   docker compose run --rm -p 80:80 certbot certbot certonly --standalone \
       --non-interactive --agree-tos --deploy-hook /deploy-hook.sh \
       -d <SERVER_HOSTNAME>

On a host where taramux already holds port 80, let it forward the challenge
to certbot's alias instead:

1. Create the project's network: ``docker compose up --no-start``.
2. Deploy taramux with the name in its ``$acme_upstream`` map and the
   project's network in its host file.
3. Issue the certificate on the alias, without publishing port 80:

   .. code-block:: sh

      docker compose run --rm --use-aliases certbot certbot certonly \
          --standalone --non-interactive --agree-tos \
          --deploy-hook /deploy-hook.sh -d <SERVER_HOSTNAME>

Renewal
-------

Certbot renews with ``--standalone``: Let's Encrypt fetches the challenge
from certbot itself, on port 80 of the ``<COMPOSE_PROJECT_NAME>-certbot``
alias. How it reaches certbot depends on the project.

With nginx, which owns port 80, forward the challenge in its port 80
server:

.. code-block:: nginx

   location ^~ /.well-known/acme-challenge/ {
       resolver 127.0.0.11 valid=10s;
       set $upstream http://taramid-certbot;
       proxy_pass $upstream;
   }

Without a web server, publish certbot's port 80 in the production compose
file (``compose.yml`` can't override an included service):

.. code-block:: yaml

   services:
     certbot:
       ports:
         - '80:80'

Certbot only listens during a renewal, so the challenge path answers 502
the rest of the time.

Environment contract
--------------------

.. list-table::
   :header-rows: 1
   :widths: 20 10 15 55

   * - Variable
     - Required
     - Default
     - Purpose
   * - ``SERVER_HOSTNAME``
     - yes
     - —
     - Primary cert CN; must match a ``live/<SERVER_HOSTNAME>/`` directory under ``/etc/letsencrypt``
   * - ``COMPOSE_PROJECT_NAME``
     - yes
     - set by compose
     - Prefix of certbot's network alias, ``<COMPOSE_PROJECT_NAME>-certbot``
   * - ``CERT_SELF_SIGNED``
     - no
     - ``0``
     - When ``1``, generates a self-signed certificate for ``SERVER_HOSTNAME`` (and the IPs of ``IPV4_NETWORK``) instead of renewing with Let's Encrypt, for development and tests

What the deploy hook does
-------------------------

On every successful renewal, ``deploy-hook.sh`` copies
``live/${SERVER_HOSTNAME}/privkey.pem`` and ``fullchain.pem`` into
``live/privkey.pem`` and ``live/fullchain.pem``, so consumers can reference
hostname-agnostic paths.

Reloading consumers
-------------------

Certbot doesn't signal other containers, so it needs no Docker socket. Each
consumer watches ``live/fullchain.pem`` on the shared volume and reloads
itself when it changes. For nginx, mount ``reload-on-cert-change.sh`` in
``/docker-entrypoint.d/``, which the stock entrypoint runs before nginx
starts:

.. code-block:: yaml

   services:
     nginx:
       volumes:
         - certbot-certs:/etc/letsencrypt:ro
         - ./taracert/nginx/reload-on-cert-change.sh:/docker-entrypoint.d/50-reload-on-cert-change.sh:ro
       environment:
         - CERT_RELOAD_INTERVAL=${CERT_RELOAD_INTERVAL:-300}
         - CERT_RELOAD_FILE=${CERT_RELOAD_FILE:-/etc/letsencrypt/live/fullchain.pem}

It checks the certificate every ``CERT_RELOAD_INTERVAL`` seconds, ``300`` by
default, and runs ``nginx -s reload`` when ``CERT_RELOAD_FILE``, by default
``/etc/letsencrypt/live/fullchain.pem``, changes.

Behind taramux
--------------

taramux passes TLS through with the PROXY protocol. To take the client's
address only from it, mount ``trusted-proxies.sh`` in ``/docker-entrypoint.d/``:

.. code-block:: yaml

   services:
     nginx:
       volumes:
         - ./taracert/nginx/trusted-proxies.sh:/docker-entrypoint.d/40-trusted-proxies.sh:ro
       environment:
         - NGINX_TRUSTED_PROXIES=${NGINX_TRUSTED_PROXIES:-}

It writes a ``set_real_ip_from`` for each address or network in
``NGINX_TRUSTED_PROXIES``, separated by spaces or commas, to
``/etc/nginx/trusted_proxies.conf``. Empty trusts no proxy:

.. code-block:: nginx

   include /etc/nginx/trusted_proxies.conf;
   real_ip_header proxy_protocol;

Security headers
----------------

``security_headers.inc`` sets the headers every HTTPS server sends,
including HSTS with preload. The project adds the ones that depend on its
pages, ``X-Frame-Options`` and ``Content-Security-Policy``, in its own include:

.. code-block:: yaml

   services:
     nginx:
       volumes:
         - ./taracert/nginx/security_headers.inc:/etc/nginx/taracert/security_headers.inc:ro

.. code-block:: nginx

   include /etc/nginx/taracert/security_headers.inc;
   add_header X-Frame-Options "SAMEORIGIN" always;
   add_header Content-Security-Policy "frame-ancestors 'self'" always;

Self-signed bootstrap
---------------------

With ``CERT_SELF_SIGNED=1``, ``generate-cert.sh`` creates a self-signed cert
layout under ``/etc/letsencrypt/`` that mimics Let's Encrypt's directory
structure, for development and tests where the real ACME flow can't run. The
certificate covers ``SERVER_HOSTNAME`` and the IPs of ``IPV4_NETWORK``.

Updating
--------

Bump the certbot image version in ``compose.yml``, tag the submodule, then in
each consuming project:

.. code-block:: sh

   git submodule update --remote taracert
