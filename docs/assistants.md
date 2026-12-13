# AI assistants

Attic has an MCP endpoint, so Claude and other assistants can work with the files of the
person who connects them. The owner turns it on in the setup wizard (**Features › AI
assistants**) or in **Server › Settings**.

## Connecting

Add a custom connector with the address `https://<your-attic-address>/mcp`. The assistant
opens Attic's sign-in page; after you sign in, Attic shows what the assistant asked for and
you choose what to allow:

| Permission | Lets the assistant |
| --- | --- |
| Read | List, search and read your files |
| Write | Create folders, write, move and delete files |
| Share | Create share links |
| Admin | See the storage report (admins only) |

Each assistant then appears in **Account › Devices**, where you can disconnect it.
Changes it makes are recorded in your activity like any other device's.

## Tools

| Tool | Does |
| --- | --- |
| `list_folder` | Lists a folder. Shared folders appear at the top level. |
| `search` | Finds files by name, optionally by type |
| `read_file` | Reads a text file (up to 512 KB) |
| `file_info` | Size, dates, versions and sharing for one item |
| `create_folder`, `write_file`, `move`, `delete` | Change files (Write) |
| `create_link` | Makes a share link (Share) |
| `storage_report` | Space used per person (Admin) |

Paths start at your own folder, for example `Documents/Taxes`. Deleted items go to the
trash, as they do everywhere else.
