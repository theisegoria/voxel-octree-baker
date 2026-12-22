# Studio Link support for SVOB 2 and SVOE 2

**Adopted.** With owner approval the shared implementation landed in studio-suite at c96ae45. Each tool takes the shared files from there and pins its own copy. The [original proposed patch](studiolink-svo-v2.patch) is historical. Do not apply it to the updated files.

The [current contract](../STUDIOLINK.md#voxel-snapshots-and-edit-logs) keeps schema 1 and uses the payload major version. Shared C99 hosts can set `SL_SVO_MAX_VERSION` to 1 before including the header. Previously shipped binaries retain their original generic refusal message.

Run `python3 script/check_svo_link.py` from a checkout with a Release CLI. An isolated queue carries an unedited v1 snapshot, a v1 log, a generation-two stream, a v2 brick log and another v1 snapshot. The tests compare the first two tickets to pre-upgrade hashes, replay the brick log, compare all delivered bytes, exercise both receiver limits and reject a modified stream with the original CRC. The inspection host deliberately acknowledges inspected assets without applying them to a game.
