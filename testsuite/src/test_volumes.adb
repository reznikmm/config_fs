--  SPDX-FileCopyrightText: 2026 Max Reznik <reznikmm@gmail.com>
--
--  SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception

with Interfaces;

with Config_FS.Volumes;

package body Test_Volumes is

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

   package Volumes is new Config_FS.Volumes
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

   Flash_Size : constant := 128 * 1024;

   type Flash_Memory is
     array (Interfaces.Unsigned_32 range 0 .. Flash_Size - 1)
       of Interfaces.Unsigned_8;

   type Flash_Access is access Flash_Memory;

   function New_Flash return Flash_Access is
     (new Flash_Memory'[others => 16#FF#]);

   type Power_Supply is record
      Writes_Left : Natural := Natural'Last;
      --  Writes completed before the power is lost
      Torn        : Boolean := False;
      --  Program the first half of the write cut by the power loss
      Writes_Done : Natural := 0;
      --  Number of completed writes
   end record;
   --  After the power loss the flash ignores writes, the program continues

   procedure Drain
     (Op     : in out Trendy_Test.Operation'Class;
      Log    : in out Volumes.Volume;
      DB     : in out Database;
      Flash  : in out Flash_Memory;
      Power  : in out Power_Supply);
   --  Execute actions until No_Action, emulating NOR flash programming

   procedure Drain
     (Op     : in out Trendy_Test.Operation'Class;
      Log    : in out Volumes.Volume;
      DB     : in out Database;
      Flash  : in out Flash_Memory);
   --  The same with a reliable power supply

   procedure Mount
     (Op    : in out Trendy_Test.Operation'Class;
      Log   : in out Volumes.Volume;
      DB    : in out Database;
      Flash : in out Flash_Memory);
   --  Drain the mount actions and check that the journal is ready

   -----------
   -- Drain --
   -----------

   procedure Drain
     (Op     : in out Trendy_Test.Operation'Class;
      Log    : in out Volumes.Volume;
      DB     : in out Database;
      Flash  : in out Flash_Memory;
      Power  : in out Power_Supply)
   is
      Action : Config_FS.IO_Action;
      Last   : Natural;
      --  Number of bytes of a write that reach the flash
   begin
      for Step in 1 .. 100_000 loop
         Volumes.Process_IO (Log, Action, DB);

         exit when Action.Size = 0;

         Op.Assert (Action.Offset + Interfaces.Unsigned_32 (Action.Size)
                      <= Flash_Size);

         case Action.Kind is
            when Config_FS.Read =>
               for J in Action.Data'Range loop
                  Action.Data (J) :=
                    Flash (Action.Offset + Interfaces.Unsigned_32 (J - 1));
               end loop;

            when Config_FS.Write =>
               if Power.Writes_Left = 0 then
                  Last := (if Power.Torn then Action.Size / 2 else 0);
                  Power.Torn := False;
               else
                  Last := Action.Size;
                  Power.Writes_Left := Power.Writes_Left - 1;
                  Power.Writes_Done := Power.Writes_Done + 1;
               end if;

               for J in 1 .. Last loop
                  declare
                     Address : constant Interfaces.Unsigned_32 :=
                       Action.Offset + Interfaces.Unsigned_32 (J - 1);
                  begin
                     Flash (Address) := Flash (Address) and Action.Data (J);
                  end;
               end loop;
         end case;
      end loop;
   end Drain;

   procedure Drain
     (Op     : in out Trendy_Test.Operation'Class;
      Log    : in out Volumes.Volume;
      DB     : in out Database;
      Flash  : in out Flash_Memory)
   is
      Power : Power_Supply;
   begin
      Drain (Op, Log, DB, Flash, Power);
   end Drain;

   -----------
   -- Mount --
   -----------

   procedure Mount
     (Op    : in out Trendy_Test.Operation'Class;
      Log   : in out Volumes.Volume;
      DB    : in out Database;
      Flash : in out Flash_Memory) is
   begin
      Drain (Op, Log, DB, Flash);
      Op.Assert (Volumes.Is_Ready (Log));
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
      Log   : Volumes.Volume;
      DB    : Database;
   begin
      Op.Register (Parallelize => False);
      Mount (Op, Log, DB, Flash.all);

      Op.Assert (Flash (0 .. 4) = [16#50#, 16#4C#, 16#4F#, 16#47#, 16#02#]);
      --  The first name slot holds the first parameter name
      Op.Assert (Flash (16) = Character'Pos ('V'));
      Op.Assert (not Volumes.File_Is_Open (Log));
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
         Log : Volumes.Volume;
         DB  : Database;
      begin
         Mount (Op, Log, DB, Flash.all);

         for Value in Interfaces.Unsigned_32 range 1 .. 10 loop
            Op.Assert (Volumes.Can_Change_Parameter (Log));
            Volumes.Change_Parameter_Value (Log, Version, Value);
            Drain (Op, Log, DB, Flash.all);
         end loop;

         Volumes.Change_Parameter_Value (Log, Speed, 16#DEAD_BEEF#);
         Drain (Op, Log, DB, Flash.all);
         Op.Assert (DB.Values (Version) = 10);
      end;

      declare
         Log : Volumes.Volume;
         DB  : Database;
      begin
         Mount (Op, Log, DB, Flash.all);
         Op.Assert (DB.Values (Version) = 10);
         Op.Assert (DB.Values (Speed) = 16#DEAD_BEEF#);

         --  The journal keeps working after remount
         Volumes.Change_Parameter_Value (Log, Version, 11);
         Drain (Op, Log, DB, Flash.all);
      end;

      declare
         Log : Volumes.Volume;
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
         Log     : Volumes.Volume;
         DB      : Database;
         Is_Full : Boolean;
         Fulls   : Natural := 0;
      begin
         Mount (Op, Log, DB, Flash.all);

         for J in 1 .. 60 loop
            Op.Assert (Volumes.Can_Increment_Parameter (Log, Boot_Count));
            Volumes.Increment_Parameter_Value (Log, Boot_Count, Is_Full);
            Drain (Op, Log, DB, Flash.all);

            if Is_Full then
               Fulls := Fulls + 1;
            end if;
         end loop;

         Op.Assert (Fulls = 1);
         Op.Assert (DB.Values (Boot_Count) = 60);
      end;

      declare
         Log : Volumes.Volume;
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
      Data   : constant Config_FS.Byte_Array (1 .. Length) :=
        [for J in 1 .. Length => Interfaces.Unsigned_8 (J)];
      Offset : Interfaces.Unsigned_32;
   begin
      Op.Register (Parallelize => False);

      declare
         Log  : Volumes.Volume;
         DB   : Database;
         From : Positive := Data'First;
      begin
         Mount (Op, Log, DB, Flash.all);

         Op.Assert (Volumes.Can_Open_File (Log));
         Volumes.Open_File (Log, Log_File);
         Drain (Op, Log, DB, Flash.all);

         while From <= Data'Last loop
            declare
               To : constant Positive := Positive'Min (From + 15, Data'Last);
            begin
               Volumes.Write_File (Log, Data (From .. To));
               Drain (Op, Log, DB, Flash.all);

               --  A parameter update between file writes
               Volumes.Change_Parameter_Value
                 (Log, Speed, Interfaces.Unsigned_32 (From));
               Drain (Op, Log, DB, Flash.all);

               From := To + 1;
            end;
         end loop;

         Volumes.Close_File (Log);
         Drain (Op, Log, DB, Flash.all);

         Op.Assert (not Volumes.File_Is_Open (Log));
         Op.Assert (DB.Lengths (Log_File) = Length);
         Offset := DB.Offsets (Log_File);
         for J in Data'Range loop
            Op.Assert
              (Flash (Offset + Interfaces.Unsigned_32 (J - 1)) = Data (J));
         end loop;
      end;

      declare
         Log : Volumes.Volume;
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
         Log : Volumes.Volume;
         DB  : Database;
      begin
         Mount (Op, Log, DB, Flash.all);

         for Value in Interfaces.Unsigned_32 range 1 .. 20_000 loop
            exit when not Volumes.Can_Change_Parameter (Log);
            Volumes.Change_Parameter_Value (Log, Version, Value);
            Drain (Op, Log, DB, Flash.all);
            Last := Value;
         end loop;

         Op.Assert (not Volumes.Can_Change_Parameter (Log));
         Op.Assert (not Volumes.Can_Increment_Parameter (Log, Boot_Count));
         Op.Assert (not Volumes.Can_Open_File (Log));
         Op.Assert (Last > 15_000);
      end;

      declare
         Log : Volumes.Volume;
         DB  : Database;
      begin
         Mount (Op, Log, DB, Flash.all);
         Op.Assert (DB.Values (Version) = Last);
      end;
   end Test_No_Space;

   ---------------------
   -- Test_Power_Loss --
   ---------------------

   procedure Test_Power_Loss
     (Op : in out Trendy_Test.Operation'Class)
   is
      Flash      : constant Flash_Access := New_Flash;
      First_Blob : constant := 16#1000#;
      Log_Data   : constant Config_FS.Byte_Array (1 .. 37) :=
        [for J in 1 .. 37 => Interfaces.Unsigned_8 (J)];
      Mission    : constant Config_FS.Byte_Array (1 .. 21) :=
        [for J in 1 .. 21 => Interfaces.Unsigned_8 (100 + J)];

      procedure Write_File
        (Log  : in out Volumes.Volume;
         DB   : in out Database;
         Kind : Volumes.File_Name_Index;
         Data : Config_FS.Byte_Array;
         Power : in out Power_Supply);
      --  Open, write and close a file

      procedure Run_Scenario (Power : in out Power_Supply);
      --  Format the flash, update parameters and write a file

      function Has_File
        (DB   : Database;
         Kind : Parameter_Kind;
         Data : Config_FS.Byte_Array) return Boolean;
      --  Check that the file is published with the given content

      --------------
      -- Has_File --
      --------------

      function Has_File
        (DB   : Database;
         Kind : Parameter_Kind;
         Data : Config_FS.Byte_Array) return Boolean is
      begin
         if DB.Lengths (Kind) /= Data'Length then
            return False;
         end if;

         for J in Data'Range loop
            if Flash (DB.Offsets (Kind) + Interfaces.Unsigned_32 (J - 1))
              /= Data (J)
            then
               return False;
            end if;
         end loop;

         return True;
      end Has_File;

      ------------------
      -- Run_Scenario --
      ------------------

      procedure Run_Scenario (Power : in out Power_Supply) is
         Log     : Volumes.Volume;
         DB      : Database;
         Is_Full : Boolean;
      begin
         Drain (Op, Log, DB, Flash.all, Power);
         Op.Assert (Volumes.Is_Ready (Log));

         for Value in Interfaces.Unsigned_32 range 1 .. 3 loop
            Volumes.Change_Parameter_Value (Log, Version, Value);
            Drain (Op, Log, DB, Flash.all, Power);
         end loop;

         for J in 1 .. 3 loop
            Volumes.Increment_Parameter_Value (Log, Boot_Count, Is_Full);
            Drain (Op, Log, DB, Flash.all, Power);
         end loop;

         Write_File (Log, DB, Log_File, Log_Data, Power);

         Volumes.Change_Parameter_Value (Log, Speed, 7);
         Drain (Op, Log, DB, Flash.all, Power);
      end Run_Scenario;

      ----------------
      -- Write_File --
      ----------------

      procedure Write_File
        (Log  : in out Volumes.Volume;
         DB   : in out Database;
         Kind : Volumes.File_Name_Index;
         Data : Config_FS.Byte_Array;
         Power : in out Power_Supply)
      is
         From : Positive := Data'First;
      begin
         Op.Assert (Volumes.Can_Open_File (Log));
         Volumes.Open_File (Log, Kind);
         Drain (Op, Log, DB, Flash.all, Power);

         while From <= Data'Last loop
            declare
               To : constant Positive := Positive'Min (From + 15, Data'Last);
            begin
               Volumes.Write_File (Log, Data (From .. To));
               Drain (Op, Log, DB, Flash.all, Power);
               From := To + 1;
            end;
         end loop;

         Volumes.Close_File (Log);
         Drain (Op, Log, DB, Flash.all, Power);
      end Write_File;

      Total : Natural;
   begin
      Op.Register (Parallelize => False);

      declare
         Power : Power_Supply;
      begin
         Run_Scenario (Power);
         Total := Power.Writes_Done;
      end;

      for Writes in 0 .. Total loop
         for Torn in Boolean loop
            Flash.all := [others => 16#FF#];

            declare
               Power : Power_Supply := (Writes, Torn, 0);
            begin
               Run_Scenario (Power);
            end;

            declare
               Log        : Volumes.Volume;
               DB         : Database;
               Log_Offset : Interfaces.Unsigned_32;
            begin
               Drain (Op, Log, DB, Flash.all);

               if not Volumes.Is_Ready (Log) then
                  --  Recovery of an open blob is not implemented yet
                  Op.Assert (Flash (First_Blob + 7) = 16#7F#);
               else
                  --  Each value is either old or new, and a later update
                  --  survives only together with earlier ones.
                  Op.Assert (DB.Values (Version) <= 3);
                  Op.Assert (DB.Values (Boot_Count) <= 3);
                  Op.Assert (DB.Values (Speed) in 0 | 7);
                  Op.Assert
                    (DB.Offsets (Log_File) = 0
                     or else Has_File (DB, Log_File, Log_Data));

                  if DB.Values (Boot_Count) > 0 then
                     Op.Assert (DB.Values (Version) = 3);
                  end if;

                  if DB.Offsets (Log_File) /= 0 then
                     Op.Assert (DB.Values (Boot_Count) = 3);
                  end if;

                  if DB.Values (Speed) = 7 then
                     Op.Assert (DB.Offsets (Log_File) /= 0);
                  end if;

                  --  The volume keeps working after the recovery
                  Log_Offset := DB.Offsets (Log_File);

                  declare
                     Power : Power_Supply;
                  begin
                     Write_File (Log, DB, Mission_File, Mission, Power);
                  end;

                  Op.Assert (Volumes.Can_Change_Parameter (Log));
                  Volumes.Change_Parameter_Value (Log, Version, 4);
                  Drain (Op, Log, DB, Flash.all);

                  declare
                     Log : Volumes.Volume;
                     DB  : Database;
                  begin
                     Mount (Op, Log, DB, Flash.all);
                     Op.Assert (DB.Values (Version) = 4);
                     Op.Assert (DB.Offsets (Log_File) = Log_Offset);
                     Op.Assert (Has_File (DB, Mission_File, Mission));
                  end;
               end if;
            end;
         end loop;
      end loop;
   end Test_Power_Loss;

end Test_Volumes;
