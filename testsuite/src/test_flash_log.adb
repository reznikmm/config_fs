--  SPDX-FileCopyrightText: 2026 Max Reznik <reznikmm@gmail.com>
--
--  SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception

with Interfaces;

with Config_FS.Flash_Log;

package body Test_Flash_Log is

   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_16;
   use type Interfaces.Unsigned_32;

   type Parameter_Kind is
     (Version, Speed, Boot_Count, Error_Count, Log_File, Mission_File);

   procedure To_Parameter_Name
     (Value : out String;
      Kind  : Parameter_Kind);

   procedure To_Parameter_Kind
     (Value   : String;
      Kind    : out Parameter_Kind;
      Success : out Boolean);

   type CRC_Context is record
      Value : Interfaces.Unsigned_16 := 16#FFFF#;
   end record;

   procedure Reset (Ctx : out CRC_Context);

   procedure Update
     (Ctx : in out CRC_Context; Item : Interfaces.Unsigned_8);

   function Value (Ctx : CRC_Context) return Interfaces.Unsigned_16 is
     (Ctx.Value);

   type Value_Array is array (Parameter_Kind) of Interfaces.Unsigned_32;

   type Offset_Array is array (Parameter_Kind) of Interfaces.Unsigned_32;

   type Length_Array is array (Parameter_Kind) of Interfaces.Unsigned_16;

   type Database is record
      Values  : Value_Array := [others => 0];
      Offsets : Offset_Array := [others => 0];
      Lengths : Length_Array := [others => 0];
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

   package Flash_Log is new Config_FS.Flash_Log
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

   use type Flash_Log.Operation_Result;

   Flash_Size : constant := 128 * 1024;

   type Flash_Memory is
     array (Interfaces.Unsigned_32 range 0 .. Flash_Size - 1)
       of Interfaces.Unsigned_8;

   type Flash_Access is access Flash_Memory;

   function New_Flash return Flash_Access is
     (new Flash_Memory'[others => 16#FF#]);

   procedure Drain
     (Op     : in out Trendy_Test.Operation'Class;
      Log    : in out Flash_Log.Flash_Log_State;
      DB     : in out Database;
      Flash  : in out Flash_Memory);
   --  Execute actions until No_Action, emulating NOR flash programming

   procedure Mount
     (Op    : in out Trendy_Test.Operation'Class;
      Log   : in out Flash_Log.Flash_Log_State;
      DB    : in out Database;
      Flash : in out Flash_Memory);
   --  Drain the mount actions and check that the journal is ready

   -----------
   -- Drain --
   -----------

   procedure Drain
     (Op     : in out Trendy_Test.Operation'Class;
      Log    : in out Flash_Log.Flash_Log_State;
      DB     : in out Database;
      Flash  : in out Flash_Memory)
   is
      Action : Flash_Log.IO_Action;
   begin
      for Step in 1 .. 100_000 loop
         Flash_Log.Process_IO (Log, Action, DB);

         exit when Action.Size = 0;

         Op.Assert (Action.Offset + Interfaces.Unsigned_32 (Action.Size)
                      <= Flash_Size);

         for J in Action.Data'Range loop
            declare
               Address : constant Interfaces.Unsigned_32 :=
                 Action.Offset + Interfaces.Unsigned_32 (J - 1);
            begin
               case Action.Kind is
                  when Flash_Log.Read =>
                     Action.Data (J) := Flash (Address);
                  when Flash_Log.Write =>
                     Flash (Address) := Flash (Address) and Action.Data (J);
               end case;
            end;
         end loop;
      end loop;
   end Drain;

   -----------
   -- Mount --
   -----------

   procedure Mount
     (Op    : in out Trendy_Test.Operation'Class;
      Log   : in out Flash_Log.Flash_Log_State;
      DB    : in out Database;
      Flash : in out Flash_Memory) is
   begin
      Drain (Op, Log, DB, Flash);
      Op.Assert (Flash_Log.Is_Ready (Log));
   end Mount;

   -----------------------
   -- Set_File_Metadata --
   -----------------------

   procedure Set_File_Metadata
     (DB     : in out Database;
      Kind   : Parameter_Kind;
      Offset : Interfaces.Unsigned_32;
      Length : Interfaces.Unsigned_16) is
   begin
      DB.Offsets (Kind) := Offset;
      DB.Lengths (Kind) := Length;
   end Set_File_Metadata;

   -------------------------
   -- Set_Parameter_Value --
   -------------------------

   procedure Set_Parameter_Value
     (DB    : in out Database;
      Kind  : Parameter_Kind;
      Value : Interfaces.Unsigned_32) is
   begin
      DB.Values (Kind) := Value;
   end Set_Parameter_Value;

   -----------
   -- Reset --
   -----------

   procedure Reset (Ctx : out CRC_Context) is
   begin
      Ctx := (Value => 16#FFFF#);
   end Reset;

   ------------
   -- Update --
   ------------

   procedure Update
     (Ctx : in out CRC_Context; Item : Interfaces.Unsigned_8) is
   begin
      Ctx.Value := Ctx.Value xor Interfaces.Unsigned_16 (Item);

      for J in 1 .. 8 loop
         if (Ctx.Value and 1) = 1 then
            Ctx.Value := Interfaces.Shift_Right (Ctx.Value, 1) xor 16#A001#;
         else
            Ctx.Value := Interfaces.Shift_Right (Ctx.Value, 1);
         end if;
      end loop;
   end Update;

   -----------------------
   -- To_Parameter_Kind --
   -----------------------

   procedure To_Parameter_Kind
     (Value   : String;
      Kind    : out Parameter_Kind;
      Success : out Boolean) is
   begin
      Kind := Parameter_Kind'First;
      Success := False;

      for J in Parameter_Kind loop
         declare
            Name : String (1 .. Value'Length);
         begin
            To_Parameter_Name (Name, J);

            if Name = Value then
               Kind := J;
               Success := True;
               return;
            end if;
         end;
      end loop;
   end To_Parameter_Kind;

   -----------------------
   -- To_Parameter_Name --
   -----------------------

   procedure To_Parameter_Name
     (Value : out String;
      Kind  : Parameter_Kind)
   is
      Image : constant String := Parameter_Kind'Image (Kind);
   begin
      Value := [others => ASCII.NUL];
      Value (Value'First .. Value'First + Image'Length - 1) := Image;
   end To_Parameter_Name;

   -----------------------------
   -- Test_Format_Empty_Flash --
   -----------------------------

   procedure Test_Format_Empty_Flash
     (Op : in out Trendy_Test.Operation'Class)
   is
      Flash : constant Flash_Access := New_Flash;
      Log   : Flash_Log.Flash_Log_State;
      DB    : Database;
   begin
      Op.Register (Parallelize => False);
      Mount (Op, Log, DB, Flash.all);

      Op.Assert (Flash (0 .. 4) = [16#50#, 16#4C#, 16#4F#, 16#47#, 16#02#]);
      --  The first name slot holds the first parameter name
      Op.Assert (Flash (16) = Character'Pos ('V'));
      Op.Assert (not Flash_Log.File_Is_Open (Log));
   end Test_Format_Empty_Flash;

   -----------------------------
   -- Test_Remount_Parameters --
   -----------------------------

   procedure Test_Remount_Parameters
     (Op : in out Trendy_Test.Operation'Class)
   is
      Flash : constant Flash_Access := New_Flash;
   begin
      Op.Register (Parallelize => False);

      declare
         Log : Flash_Log.Flash_Log_State;
         DB  : Database;
      begin
         Mount (Op, Log, DB, Flash.all);

         for Value in Interfaces.Unsigned_32 range 1 .. 10 loop
            Flash_Log.Change_Parameter_Value (Log, Version, Value);
            Drain (Op, Log, DB, Flash.all);
            Op.Assert (Flash_Log.Last_Result (Log) = Flash_Log.Success);
         end loop;

         Flash_Log.Change_Parameter_Value (Log, Speed, 16#DEAD_BEEF#);
         Drain (Op, Log, DB, Flash.all);
         Op.Assert (DB.Values (Version) = 10);
      end;

      declare
         Log : Flash_Log.Flash_Log_State;
         DB  : Database;
      begin
         Mount (Op, Log, DB, Flash.all);
         Op.Assert (DB.Values (Version) = 10);
         Op.Assert (DB.Values (Speed) = 16#DEAD_BEEF#);

         --  The journal keeps working after remount
         Flash_Log.Change_Parameter_Value (Log, Version, 11);
         Drain (Op, Log, DB, Flash.all);
      end;

      declare
         Log : Flash_Log.Flash_Log_State;
         DB  : Database;
      begin
         Mount (Op, Log, DB, Flash.all);
         Op.Assert (DB.Values (Version) = 11);
         Op.Assert (DB.Values (Speed) = 16#DEAD_BEEF#);
      end;
   end Test_Remount_Parameters;

   --------------------------
   -- Test_Remount_Bitmask --
   --------------------------

   procedure Test_Remount_Bitmask
     (Op : in out Trendy_Test.Operation'Class)
   is
      Flash : constant Flash_Access := New_Flash;
   begin
      Op.Register (Parallelize => False);

      declare
         Log     : Flash_Log.Flash_Log_State;
         DB      : Database;
         Is_Full : Boolean;
         Fulls   : Natural := 0;
      begin
         Mount (Op, Log, DB, Flash.all);

         for J in 1 .. 60 loop
            Flash_Log.Increment_Parameter_Value (Log, Boot_Count, Is_Full);
            Drain (Op, Log, DB, Flash.all);
            Op.Assert (Flash_Log.Last_Result (Log) = Flash_Log.Success);

            if Is_Full then
               Fulls := Fulls + 1;
            end if;
         end loop;

         Op.Assert (Fulls = 1);
         Op.Assert (DB.Values (Boot_Count) = 60);
      end;

      declare
         Log : Flash_Log.Flash_Log_State;
         DB  : Database;
      begin
         Mount (Op, Log, DB, Flash.all);
         Op.Assert (DB.Values (Boot_Count) = 60);
      end;
   end Test_Remount_Bitmask;

   -----------------------
   -- Test_Remount_File --
   -----------------------

   procedure Test_Remount_File
     (Op : in out Trendy_Test.Operation'Class)
   is
      Flash  : constant Flash_Access := New_Flash;
      Length : constant := 37;
      Data   : constant Flash_Log.Byte_Array (1 .. Length) :=
        [for J in 1 .. Length => Interfaces.Unsigned_8 (J)];
      Offset : Interfaces.Unsigned_32;
   begin
      Op.Register (Parallelize => False);

      declare
         Log  : Flash_Log.Flash_Log_State;
         DB   : Database;
         From : Positive := Data'First;
      begin
         Mount (Op, Log, DB, Flash.all);

         Flash_Log.Open_File (Log, Log_File);
         Op.Assert (Flash_Log.Last_Result (Log) = Flash_Log.Success);
         Drain (Op, Log, DB, Flash.all);

         while From <= Data'Last loop
            declare
               To : constant Positive := Positive'Min (From + 15, Data'Last);
            begin
               Flash_Log.Write_File (Log, Data (From .. To));
               Drain (Op, Log, DB, Flash.all);

               --  A parameter update between file writes
               Flash_Log.Change_Parameter_Value
                 (Log, Speed, Interfaces.Unsigned_32 (From));
               Drain (Op, Log, DB, Flash.all);

               From := To + 1;
            end;
         end loop;

         Flash_Log.Close_File (Log);
         Drain (Op, Log, DB, Flash.all);

         Op.Assert (not Flash_Log.File_Is_Open (Log));
         Op.Assert (DB.Lengths (Log_File) = Length);
         Offset := DB.Offsets (Log_File);
         for J in Data'Range loop
            Op.Assert
              (Flash (Offset + Interfaces.Unsigned_32 (J - 1)) = Data (J));
         end loop;
      end;

      declare
         Log : Flash_Log.Flash_Log_State;
         DB  : Database;
      begin
         Mount (Op, Log, DB, Flash.all);
         Op.Assert (DB.Offsets (Log_File) = Offset);
         Op.Assert (DB.Lengths (Log_File) = Length);
         Op.Assert (DB.Offsets (Mission_File) = 0);
         Op.Assert (DB.Values (Speed) = 33);
      end;
   end Test_Remount_File;

   -------------------
   -- Test_No_Space --
   -------------------

   procedure Test_No_Space
     (Op : in out Trendy_Test.Operation'Class)
   is
      Flash : constant Flash_Access := New_Flash;
      Last  : Interfaces.Unsigned_32 := 0;
   begin
      Op.Register (Parallelize => False);

      declare
         Log : Flash_Log.Flash_Log_State;
         DB  : Database;
      begin
         Mount (Op, Log, DB, Flash.all);

         for Value in Interfaces.Unsigned_32 range 1 .. 20_000 loop
            Flash_Log.Change_Parameter_Value (Log, Version, Value);
            Drain (Op, Log, DB, Flash.all);

            exit when Flash_Log.Last_Result (Log) = Flash_Log.No_Space;
            Last := Value;
         end loop;

         Op.Assert (Flash_Log.Last_Result (Log) = Flash_Log.No_Space);
         Op.Assert (Last > 15_000);
      end;

      declare
         Log : Flash_Log.Flash_Log_State;
         DB  : Database;
      begin
         Mount (Op, Log, DB, Flash.all);
         Op.Assert (DB.Values (Version) = Last);
      end;
   end Test_No_Space;

end Test_Flash_Log;
