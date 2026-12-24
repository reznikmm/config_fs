--  SPDX-FileCopyrightText: 2026 Max Reznik <reznikmm@gmail.com>
--
--  SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception

pragma SPARK_Mode;

with Interfaces;

with Config_FS.Flash_Log;

package Flash_Log_Instances is

   type Parameter_Kind is
     (Version, Speed, Boot_Count, Error_Count, Log_File, Mission_File);

   procedure To_Parameter_Kind
     (Value   : String;
      Kind    : out Parameter_Kind;
      Success : out Boolean);

   procedure To_Parameter_Name
     (Value : out String;
      Kind  : Parameter_Kind);

   type CRC_Context is record
      Value : Interfaces.Unsigned_16 := 16#FFFF#;
   end record;

   procedure Reset (Ctx : out CRC_Context);

   procedure Update
     (Ctx : in out CRC_Context; Item : Interfaces.Unsigned_8);

   function Value (Ctx : CRC_Context) return Interfaces.Unsigned_16 is
     (Ctx.Value);

   use type Interfaces.Unsigned_32;

   type Value_Array is array (Parameter_Kind) of Interfaces.Unsigned_32;

   type Offset_Array is array (Parameter_Kind) of Interfaces.Unsigned_32;

   type Length_Array is array (Parameter_Kind) of Interfaces.Unsigned_16;

   type Database is record
      Values  : Value_Array;
      Offsets : Offset_Array;
      Lengths : Length_Array;
   end record;

   function Get_Parameter_Value
     (DB : Database; Kind : Parameter_Kind) return Interfaces.Unsigned_32 is
       (DB.Values (Kind));

   procedure Set_Parameter_Value
     (DB    : in out Database;
      Kind  : Parameter_Kind;
      Value : Interfaces.Unsigned_32);

   procedure Set_File_Metadata
     (DB     : in out Database;
      Kind   : Parameter_Kind;
      Offset : Interfaces.Unsigned_32;
      Length : Interfaces.Unsigned_16);

   function File_Exists
     (DB   : Database;
      Kind : Parameter_Kind) return Boolean is
       (DB.Offsets (Kind) /= 0);

   function To_Unsigned_32 (Value : Natural) return Interfaces.Unsigned_32 is
     (Interfaces.Unsigned_32 (Value));

   package Unsigned_Flash_Log is new Config_FS.Flash_Log
     (CRC_Context        => CRC_Context,
      Parameter_Value    => Interfaces.Unsigned_32,
      "+"                => Interfaces."+",
      To_Parameter_Value => To_Unsigned_32,
      Parameter_Kind     => Parameter_Kind,
      Database           => Database,
      First_Bitmask      => Boot_Count,
      Last_Bitmask       => Error_Count,
      First_File         => Log_File,
      Last_File          => Mission_File);

   --  An instance without files and with Integer values

   type Integer_Array is array (Parameter_Kind) of Integer;

   function Get_Parameter_Value
     (DB : Integer_Array; Kind : Parameter_Kind) return Integer is
       (DB (Kind));

   procedure Set_Parameter_Value
     (DB    : in out Integer_Array;
      Kind  : Parameter_Kind;
      Value : Integer);

   function File_Exists
     (Unused_DB   : Integer_Array;
      Unused_Kind : Parameter_Kind) return Boolean is (False);

   procedure Set_File_Metadata
     (Unused_DB     : in out Integer_Array;
      Unused_Kind   : Parameter_Kind;
      Unused_Offset : Interfaces.Unsigned_32;
      Unused_Length : Interfaces.Unsigned_16) is null;

   function To_Integer (Value : Natural) return Integer is (Value);

   function Saturating_Add (Left, Right : Integer) return Integer is
     (if Right > 0 and then Left > Integer'Last - Right then Integer'Last
      elsif Right < 0 and then Left < Integer'First - Right then Integer'First
      else Left + Right);

   package Integer_Flash_Log is new Config_FS.Flash_Log
     (CRC_Context        => CRC_Context,
      Parameter_Value    => Integer,
      "+"                => Saturating_Add,
      To_Parameter_Value => To_Integer,
      Parameter_Kind     => Parameter_Kind,
      Database           => Integer_Array,
      First_Bitmask      => Speed,
      Last_Bitmask       => Speed);

end Flash_Log_Instances;
