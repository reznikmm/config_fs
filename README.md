Config_FS
=========

[![Build with Alire](https://github.com/reznikmm/config_fs/actions/workflows/alire.yml/badge.svg)](https://github.com/reznikmm/config_fs/actions/workflows/alire.yml)
[![REUSE status](https://api.reuse.software/badge/github.com/reznikmm/config_fs)](https://api.reuse.software/info/github.com/reznikmm/config_fs)

An Ada/SPARK library to store configuration parameters and small files on
flash for devices with very limited resources. The library does no I/O by
itself: it returns read/write actions that the caller executes, so it fits
any flash driver and runs without heap, tasks or exceptions.

The generic package `Config_FS.Volumes` keeps one volume (a flash chunk with
a journal of parameters and files) in its `Volume` type. The root package
`Config_FS` holds the types shared by all instances: `IO_Action` and
`Byte_Array`, so a single flash driver serves every volume.
Both are written in SPARK and proven free of run-time errors (SPARK Silver
level).

## Store parameters in flash

`Config_FS.Volumes` stores parameters and files in one 128 KiB chunk.
Streaming file writes, metadata lookup and remount of a healthy chunk are
implemented. Recovery (open or recovered blobs, corrupt records, abandoned
file records) and compaction are pending: such a chunk is refused with
the `Error` state.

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

Execute actions returned by Process_IO until No_Action. An update is accepted
only when it fits: check Can_Change_Parameter, Can_Increment_Parameter or
Can_Open_File first (they are preconditions of the corresponding operations).
When they return False, the volume is full and the caller decides what to do.
The old on-flash format is not supported.

## Writing files (prototype)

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
