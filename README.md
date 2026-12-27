Config_FS
=========

[![Build with Alire](https://github.com/reznikmm/config_fs/actions/workflows/alire.yml/badge.svg)](https://github.com/reznikmm/config_fs/actions/workflows/alire.yml)
[![REUSE status](https://api.reuse.software/badge/github.com/reznikmm/config_fs)](https://api.reuse.software/info/github.com/reznikmm/config_fs)

An Ada/SPARK library that keeps configuration parameters, counters and small
files in NOR flash on microcontrollers with a few kilobytes of RAM.

* **No I/O of its own.** The library returns read and write actions; your
  flash driver executes them. Any NOR flash works: an SPI chip, the MCU's
  internal flash, or an array in RAM for tests.
* **Journal, not rewrite.** A parameter update appends one eight-byte record,
  so a sector is erased only when the whole volume is full.
* **Cheap counters.** Boot or error counters spend one bit per increment:
  56 increments per eight-byte record.
* **Small files.** Missions, calibration tables or logs up to 64 KiB are
  streamed into the same volume between parameter updates.
* **Proven.** Written in SPARK and proven free of run-time errors (SPARK
  Silver): no heap, no tasks, no exceptions.

## Use cases

**MAVLink parameters.** The volume stores up to 255 names of 16 characters
and 32-bit values, the same shape as the MAVLink `param_id` and `param_value`
fields. A `PARAM_SET` becomes one `Change_Parameter_Value` call, and the
names in flash let a new firmware version with a different parameter list
recover the values it still knows.

**Counters.** Boot count, error count, flight count: frequently incremented
values that would otherwise wear the flash.

**Configuration files.** A mission or a calibration table written once in a
while and read directly from flash by the application.

## Supported flash

A volume occupies one 128 KiB chunk. The library only needs the usual NOR
rules: an erased byte reads 0xFF, and programming can only clear bits. A
write is 4, 8 or 16 bytes long and aligned to its own length, so it never
crosses a flash page.

* **SPI NOR, for example Winbond W25Q16.** The 2 MiB chip holds up to 16
  volumes. Erase a chunk with 64 KiB block erase commands; each write fits
  one Page Program command.
* **Internal flash of STM32F4xx with two independent banks** (for example
  STM32F42x/F43x with 2 MiB). Put the volume in the second bank: the program
  keeps running from the first bank while the second one is programmed or
  erased, and a 128 KiB sector of that bank holds exactly one volume.

## Quick start

Add the crate to your project:

```sh
alr with config_fs
```

Instantiate `Config_FS.Volumes` with your parameter list, your database (the
place where the application keeps current values in RAM) and a 16-bit CRC:

```ada
type Parameter_Kind is
  (Version, Speed, Boot_Count, Error_Count, Mission_File);
--  The first kind must not be a counter (bitmask)

package Settings is new Config_FS.Volumes
  (CRC_Context        => CRC16_Context,  --  with Reset, Update and Value
   Parameter_Value    => Interfaces.Unsigned_32,  --  any 32-bit type
   "+"                => Interfaces."+",
   To_Parameter_Value => To_Unsigned_32,
   Parameter_Kind     => Parameter_Kind,
   Database           => Database,
   First_Bitmask      => Boot_Count,  --  counters
   Last_Bitmask       => Error_Count,
   First_File         => Mission_File,  --  files
   Last_File          => Mission_File);
```

The remaining formals (`To_Parameter_Kind`, `To_Parameter_Name`,
`Get_Parameter_Value`, `Set_Parameter_Value`, `Set_File_Metadata`,
`File_Exists`) are found by name at the place of instantiation. See
`testsuite/src/test_volumes.adb` for a complete instance with a flash
emulator.

Every operation is executed by the same loop: call `Process_IO` and perform
the returned action until it returns `No_Action`. Offsets are relative to the
start of the chunk.

```ada
Volume  : Settings.Volume;
DB      : Database;
Is_Full : Boolean;

procedure Execute is
   Action : Config_FS.IO_Action;  --  must be unconstrained
begin
   loop
      Settings.Process_IO (Volume, Action, DB);
      exit when Action.Size = 0;  --  No_Action

      case Action.Kind is
         when Config_FS.Read =>
            Flash_Read (Chunk_Start + Action.Offset, Action.Data);
         when Config_FS.Write =>
            Flash_Program (Chunk_Start + Action.Offset, Action.Data);
      end case;
   end loop;
end Execute;
```

Mount the volume at startup. An erased chunk is formatted; otherwise every
stored value is passed to `Set_Parameter_Value`:

```ada
Execute;

if not Settings.Is_Ready (Volume) then
   --  The chunk is not a valid volume: erase it and mount again
end if;
```

Update a parameter, increment a counter, write a file:

```ada
if Settings.Can_Change_Parameter (Volume) then
   Settings.Change_Parameter_Value (Volume, Speed, 42);
   Execute;
end if;

if Settings.Can_Increment_Parameter (Volume, Boot_Count) then
   Settings.Increment_Parameter_Value (Volume, Boot_Count, Is_Full);
   Execute;
end if;

if Settings.Can_Open_File (Volume) then
   Settings.Open_File (Volume, Mission_File);
   Execute;

   declare
      From : Positive := Mission'First;
      To   : Positive;
   begin
      while From <= Mission'Last loop
         To := Positive'Min (From + 15, Mission'Last);  --  16 bytes at most
         exit when To - From + 1 > Settings.File_Space_Left (Volume);
         Settings.Write_File (Volume, Mission (From .. To));
         Execute;
         From := To + 1;
      end loop;
   end;

   Settings.Close_File (Volume);
   Execute;  --  now Set_File_Metadata publishes the new file
end if;
```

When a `Can_...` function returns False the volume is full. The library does
not erase anything: erase the chunk, mount it again and write the current
values from your database.

## API

| Operation | Purpose | Requires |
|-----------|---------|----------|
| `Process_IO` | Returns the next flash action; call until `No_Action` | the action from the previous call |
| `Is_Ready` | Mount finished, the volume accepts updates | |
| `Change_Parameter_Value` | Write a new value | `Can_Change_Parameter` |
| `Increment_Parameter_Value` | Add one to a counter (bitmask parameter) | `Can_Increment_Parameter` |
| `Open_File` | Start a new version of a file | `Can_Open_File`, no open file |
| `Write_File` | Append up to 16 bytes | `File_Space_Left` |
| `Close_File` | Finish the file and publish its metadata | an open file |

Every operation requires `Is_Ready`. `Process_IO` passes a new parameter
value to `Set_Parameter_Value` together with the write action that stores it.
File metadata is published with `Set_File_Metadata` only after the final
write of `Close_File` has been executed, so the database never points to an
incomplete file. Files are read directly from flash at the published offset.

## Status

Parameters, counters, streaming file writes and remount are implemented.
A power loss during a parameter update or an increment loses at most that
update. A power loss after `Open_File` but before its blob header is written
leaves an abandoned file record: mount marks it and keeps the previous version
of the file. A power loss while the blob is open (between its header and the
closed marker) is not recovered yet: such a chunk is refused (`Is_Ready`
stays False). Compaction is pending.

## How it works

Layout: `[Header + Names][Blobs ->][Free space][<- Records]`. All integers are
little-endian, records and blobs are eight-byte aligned.

The header occupies the first 4096 bytes:

| Offset | Field | Type | Comment |
|--------|-------|------|---------|
| 0x00 | Magic | u32 | "PLOG" |
| 0x04 | Format | u8 | 0x02 |
| 0x05 | Version | u8 | Initially zero |
| 0x10 | Names | 255 x c16 | Parameter and file names; unused entries are erased |

Blobs (files) start at 0x1000 and grow upward. A blob is an eight-byte header
followed by the payload padded to eight bytes:

| Offset | Field | Type | Comment |
|--------|-------|------|---------|
| 0x00 | Length | u16 | Payload bytes, at most 65,534 |
| 0x02 | CRC16 | u16 | Payload followed by the little-endian Length |
| 0x04 | Recovery length | u16 | Reserved for recovery, erased for now |
| 0x06 | Recovery CRC8 | u8 | Reserved for recovery, erased for now |
| 0x07 | State | u8 | 0xFF untouched, 0x7F open, 0x3F closed, 0x1F recovered |

Eight-byte records are allocated from the end of the chunk toward the blobs.
At least one erased slot separates records from the blobs. Erased slots contain
eight 0xFF bytes. Mount reads the name table, skips closed blobs one by one
using their lengths, binary-searches the newest record, then replays records
toward higher addresses (newest to oldest) until every parameter and file
that has a record is found. A file's length is read from its blob header.

An ordinary record contains:

| Offset | Field | Type |
|--------|-------|------|
| 0x00 | Value | 32-bit parameter value |
| 0x04 | Changed | u8 |
| 0x05 | CRC | u8 |
| 0x06 | Name-table index | u8 |
| 0x07 | Format | 0xFF |

CRC covers all eight bytes with the CRC field treated as zero.
The Changed field counts distinct names (parameters and files) written to the
journal so far; it is shared with file records.

A file record is written by Open_File before the blob is opened:

| Offset | Field | Type | Comment |
|--------|-------|------|---------|
| 0x00 | CRC | u8 | Covers all bytes, CRC and abandonment bit read as 0 and 1 |
| 0x01 | Flags | u8 | Bit 0 active-low abandoned; bit 1 set if a committed predecessor existed |
| 0x02 | Blob offset / 8 | u16 | Address of the blob header |
| 0x04 | Changed | u8 | As above |
| 0x05 | Name-table index | u8 | |
| 0x06 | Format | 0xFFFF | Distinguishes it from other records |

A bitmask record contains seven bytes of increment bits followed by its
name-table index. Each cleared bit adds one to the parameter, giving 56
increments per record. An all-zero record is a tombstone, so the first
Parameter_Kind must not be a bitmask: it gets name-table index zero, and
a bitmask at index zero would look like a tombstone.

The CRC algorithm is supplied through the generic formals CRC_Context, Reset,
Update and Value. CRC8 is the low byte of the 16-bit Value result.

The old on-flash format is not supported.

### Files

Select file names with the generic First_File and Last_File bounds, disjoint
from the bitmask range. Open_File reserves an eight-byte record and writes an
open blob marker. Write_File accepts up to 16 payload bytes per call; split
larger requests in the caller. Its precondition requires the data to fit
File_Space_Left, which accounts for both the 65,534-byte limit and the free
space in flash, so Write_File itself cannot fail. Drain Process_IO to
No_Action after every operation. Parameter updates may be issued between file
operations.

Close_File flushes padding, writes length and CRC16, then writes the closed
marker last. CRC covers payload followed by the little-endian length, so it
can be computed while streaming without rereading data. Open_File requires
Can_Open_File: room for the record and the blob header.

The application Database owns file metadata (existence, payload offset and
length). Supply the generic File_Exists and Set_File_Metadata callbacks
alongside the parameter accessors. During Open the module calls File_Exists
to determine whether a previous completed version exists. Close publishes the
new metadata with Set_File_Metadata only on the Process_IO call following the
final marker write, after that write has been executed. Until then, the
previous version stays in the database. After remount Set_File_Metadata is
called once for every file found in the journal.

Read the metadata from your database and read flash directly; Offset points
to payload. Volume has no metadata array or public Get_File operation.
No data-read API is provided.

## SPARK

Contracts a caller has to respect:

* `Process_IO` requires the action returned by its previous call (with Data
  filled for reads): `Expected_Data_Size (Self) in 0 | Action.Size`, and the
  actual for Action must be unconstrained (a variable of type `IO_Action`
  without a discriminant constraint). Only Data is inspected, not Offset.
* `Change_Parameter_Value` requires `Can_Change_Parameter (Self)`: room for
  one more record in the log.
* `Increment_Parameter_Value` requires a bitmask parameter
  (`Kind in First_Bitmask .. Last_Bitmask`) and
  `Can_Increment_Parameter (Self, Kind)`: a free bit in the active bitmask
  record or room for a new one. A full value record of a bitmask parameter
  goes through `Change_Parameter_Value` and needs `Can_Change_Parameter`.
* `Open_File` requires `Can_Open_File (Self)`.

The private state carries a type invariant that keeps every offset aligned
and inside the chunk. Corrupted data never causes a run-time error: a blob
length crossing the chunk end or a bitmask record of a non-bitmask parameter
puts the journal into the `Error` state or is skipped.

GNATprove analyzes a generic only through its instances, so `prove/` holds
two instances used for proof (`Unsigned_32` values with files, `Integer`
values without files):

```sh
alr exec -- gnatprove -P prove/prove.gpr --level=1 -j0
```

## Build And Test

```sh
alr build
alr test
```

## Maintainer

[Max Reznik](https://github.com/reznikmm)

## License

Licensed under Apache-2.0 WITH LLVM-exception. See `LICENSES/` and `REUSE.toml`.
