from .rpc import (
    IsabelleError, IsabelleInterrupt, Connection,
    RemoteProcedure, Remote_Procedures, isabelle_remote_procedure,
    Server, end_host,
    isabelle_home_user, mk_logger_, launch_server_, fork_and_launch__, run_attached__,
    _load_remote_procedures,
)
from .unicode import (get_SYMBOLS, get_REVERSE_SYMBOLS, get_SYMBOLS_AND_REVERSED,
                      get_LETTER_SYMBOLS,
                      pretty_unicode, pretty_unicode_indexed, unicode_of_ascii, ascii_of_unicode,
                      SUBSUP_TRANS_TABLE, SUBSUP_RESTORE_TABLE, IsaTerm)
from .position import IsabellePosition, Position
from .universal_key import (
    EntityKind, Entity, destruct_key,
    universal_key_of, universal_key_and_name_of, universal_key,
)
from . import theory_hash
from . import context
from . import dialogue
from . import run_python

# @isabelle_remote_procedure("test_dialogue")
# def test_dialogue(arg, connection: Connection):
#     import Isabelle_RPC_Host.dialogue  # noqa: F811
#     answer = connection.dialogue("How are you?", ["Good", "Bad"])
#     if answer == "Good":
#         connection.writeln("Glad to hear that!")
#     else:
#         connection.writeln("Hope you feel better soon!")
#     return answer