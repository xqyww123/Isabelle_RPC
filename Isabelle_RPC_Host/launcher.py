#!/usr/bin/env python3
"""Entry point of the Isabelle RPC host server."""
import asyncio
import os
import sys

import Isabelle_RPC_Host


def listen_address() -> str:
    """The address given as the argument, else RPC_Listen, else RPC_Host."""
    if len(sys.argv) > 1:
        return sys.argv[1]
    dialled = os.environ.get('RPC_Host')
    listen = os.environ.get('RPC_Listen')
    if listen and not dialled:
        sys.exit("RPC_Listen is set but RPC_Host is not: set RPC_Host to the address "
                 "at which Isabelle reaches this host.")
    return listen or dialled or '127.0.0.1:27182'


def main():
    # No logging.basicConfig here: mk_logger_ below configures the root logger
    # itself (with force=True).  Doing it here as well only ever added a second
    # stderr handler that doubled every line.
    addr = listen_address()

    # Check for log file argument
    log_file = None
    if len(sys.argv) > 2:
        log_file = sys.argv[2]
    logger = Isabelle_RPC_Host.mk_logger_(addr, log_file)
    Isabelle_RPC_Host._load_remote_procedures(logger)
    print(Isabelle_RPC_Host.Remote_Procedures)

    # Create and start the server
    with Isabelle_RPC_Host.Server(addr, logger) as server:
        asyncio.run(server.run_server())


if __name__ == "__main__":
    main()
