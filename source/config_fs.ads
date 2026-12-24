--  SPDX-FileCopyrightText: 2026 Max Reznik <reznikmm@gmail.com>
--
--  SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
------------------------------------------------------------------

with Interfaces;

package Config_FS
  with SPARK_Mode => On
is
   pragma Pure;

   --  Types shared by all volume instances: the flash driver executes
   --  IO_Action independently of a particular Config_FS.Volumes instance.

   type Operation_Result is (Success, No_Space);
   --  Result of an operation requested on a volume

   subtype Byte is Interfaces.Unsigned_8;

   type Byte_Array is array (Positive range <>) of Byte;

   type IO_Action_Kind is (Read, Write);

   subtype Chunk_Offset is Natural range 0 .. 16;

   use type Interfaces.Unsigned_32;

   type IO_Action
     (Kind : IO_Action_Kind := Read;
      Size : Chunk_Offset := 0) is
   record
      Offset : Interfaces.Unsigned_32 := 0;
      Data   : Byte_Array (1 .. Size) := [others => 0];
   end record
     with Dynamic_Predicate =>
       IO_Action.Size mod 4 = 0 and then IO_Action.Offset mod 4 = 0;
   --
   --  Input/Output action to read or write a flash chunk. Offset is relative
   --  to the chunk start. Offset, Data'Length and Data'Position are word
   --  aligned to allow mapping to 32-bit words in an implementation.

   No_Action : constant IO_Action := (Read, 0, 0, others => <>);

end Config_FS;
