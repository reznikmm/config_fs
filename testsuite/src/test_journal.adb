--  SPDX-FileCopyrightText: 2026 Max Reznik <reznikmm@gmail.com>
--
--  SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception

with Ada.Direct_IO;
with Ada.Directories;
with Interfaces;

with Trendy_Test.Assertions;
with Trendy_Locations;

with Config_FS.Flash_Log;

with Test_Parameters;
with Test_X25CRC;

package body Test_Journal is

   procedure Reset_CRC (Ctx : out Test_X25CRC.Checksum) is
   begin
      Ctx := (Repr => True, Low => 16#FF#, High => 16#FF#);
   end Reset_CRC;

   function CRC_Value
     (Ctx : Test_X25CRC.Checksum) return Interfaces.Unsigned_16
   is
      use type Interfaces.Unsigned_16;
   begin
      return Interfaces.Shift_Left (Interfaces.Unsigned_16 (Ctx.High), 8)
        or Interfaces.Unsigned_16 (Ctx.Low);
   end CRC_Value;

   package Integer_Log is

      type Parameter_Kind is
        (PARAM_2,
         PARAM_1,
         PARAM_TO_DELETE);

      procedure To_Parameter_Kind
        (Value   : String;
         Kind    : out Parameter_Kind;
         Success : out Boolean);

      procedure To_Parameter_Name
        (Value : out String;
         Kind  : Parameter_Kind);

      type Integer_Array is array (Parameter_Kind) of Integer;

      function Get_Parameter_Value
        (DB : Integer_Array; Kind : Parameter_Kind) return Integer is
           (DB (Kind));

      procedure Set_Parameter_Value
        (DB    : in out Integer_Array;
         Kind  : Parameter_Kind;
         Value : Integer);

      function File_Exists
        (Dummy  : Integer_Array;
         Ignore : Parameter_Kind) return Boolean is
           (raise Program_Error with "No files in the parameter database");

      procedure Set_File_Metadata
        (DB     : in out Integer_Array;
         Kind   : Parameter_Kind;
         Offset : Interfaces.Unsigned_32;
         Length : Interfaces.Unsigned_16) is null;

      package Flash_Log is new Config_FS.Flash_Log
        (CRC_Context        => Test_X25CRC.Checksum,
         Reset              => Reset_CRC,
         Update             => Test_X25CRC.Update,
         Value              => CRC_Value,
         Parameter_Value    => Integer,
         --  "+"                => ,
         To_Parameter_Value => "+",
         Parameter_Kind     => Parameter_Kind,
         Database           => Integer_Array,
         First_Bitmask      => PARAM_1,
         Last_Bitmask       => PARAM_1);

      subtype Parameter_Name is Test_Parameters.Parameter_Name;

      function Z
        (Length : Positive) return String renames Test_Parameters.Z;

      type Parameter_Name_Map is array (Parameter_Kind) of Parameter_Name;

      Parameter_Names : constant Parameter_Name_Map :=
        [PARAM_1 => "PARAM_1" & Z (9),
         PARAM_2 => "PARAM_2" & Z (9),
         PARAM_TO_DELETE => "PARAM_TO_DELETE" & Z (1)];

      package Naming is new Test_Parameters.Generic_Parameters
        (Parameter_Kind, Parameter_Name_Map, Parameter_Names);

      Initial : constant Integer_Array := [9, 2, 3];

   end Integer_Log;

   package body Integer_Log is

      procedure Set_Parameter_Value
        (DB    : in out Integer_Array;
         Kind  : Parameter_Kind;
         Value : Integer) is
      begin
         DB (Kind) := Value;
      end Set_Parameter_Value;

      procedure To_Parameter_Kind
        (Value   : String;
         Kind    : out Parameter_Kind;
         Success : out Boolean) is
      begin
         Naming.To_Parameter_Kind (Value, Kind, Success);
      end To_Parameter_Kind;

      procedure To_Parameter_Name
        (Value : out String;
         Kind  : Parameter_Kind) is
      begin
         Value := Naming.To_String (Kind);
      end To_Parameter_Name;

   end Integer_Log;

   generic
      with package Log is new Config_FS.Flash_Log (<>);
   package File_IO is
      procedure Create (Name : String);
      procedure Open (Name : String);
      procedure Close;
      procedure Delete (Name : String);
      procedure Do_IO (Action : in out Log.IO_Action);
   end File_IO;

   package body File_IO is
      package Byte_IO is new Ada.Direct_IO (Log.Byte);

      File : Byte_IO.File_Type;

      procedure Close is
      begin
         Byte_IO.Close (File);
      end Close;

      procedure Create (Name : String) is
      begin
         Byte_IO.Create (File, Byte_IO.Inout_File, Name);

         for J in 1 .. 2 ** 17 loop
            Byte_IO.Write (File, 16#FF#);
         end loop;
      end Create;

      procedure Delete (Name : String) is
      begin
         Byte_IO.Close (File);
         Ada.Directories.Delete_File (Name);
      end Delete;

      procedure Do_IO (Action : in out Log.IO_Action) is
         use type Byte_IO.Count;
         use type Log.Byte;
      begin
         case Action.Kind is
            when Log.Read =>
               Byte_IO.Set_Index (File, 1 + Byte_IO.Count (Action.Offset));

               for Index in Action.Data'Range loop
                  Byte_IO.Read (File, Action.Data (Index));
               end loop;

            when Log.Write =>
               Byte_IO.Set_Index (File, 1 + Byte_IO.Count (Action.Offset));

               for Index in Action.Data'Range loop
                  declare
                     Position : constant Byte_IO.Count :=
                       1 + Byte_IO.Count (Action.Offset) +
                         Byte_IO.Count (Index - Action.Data'First);
                     Old : Log.Byte;
                  begin
                     Byte_IO.Read (File, Old, Position);
                     if (Old and Action.Data (Index)) /= Action.Data (Index)
                     then
                        raise Program_Error with "Flash write sets a bit";
                     end if;
                     Byte_IO.Write (File, Action.Data (Index), Position);
                  end;
               end loop;
         end case;
      end Do_IO;

      procedure Open (Name : String) is
      begin
         Byte_IO.Open (File, Byte_IO.Inout_File, Name);
      end Open;

   end File_IO;

   ----------------
   -- Increments --
   ----------------

   procedure Increments (T : in out Trendy_Test.Operation'Class) is
      use type Integer_Log.Flash_Log.IO_Action;
      use type Integer_Log.Integer_Array;

      package IO is new File_IO (Integer_Log.Flash_Log);

      function No_Action return Integer_Log.Flash_Log.IO_Action is
        (Integer_Log.Flash_Log.No_Action);

      procedure Assert
        (Ok    : Boolean;
         Where : Trendy_Locations.Source_Location :=
           Trendy_Locations.Make_Source_Location) is
      begin
         Trendy_Test.Assertions.Assert (T, Ok, Where);
      end Assert;

      Name : constant String := "f03.dmp";

   begin
      T.Register;

      declare
         DB   : Integer_Log.Integer_Array := Integer_Log.Initial;
         Log  : Integer_Log.Flash_Log.Flash_Log_State;
         Next : Integer_Log.Flash_Log.IO_Action := No_Action;
         Full : Boolean;

      begin
         IO.Create (Name);

         for J in 1 .. 25 loop
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            exit when Next = No_Action;
            IO.Do_IO (Next);
         end loop;

         Assert (Integer_Log.Flash_Log.Is_Ready (Log));
         Assert (Next = No_Action);
         --  Check that 25 actions are enough to get ready

         Assert (DB = [9, 2, 3]);
         --  Check that emtpy log doesn't change parameters' default values

         for J in 1 .. 3 loop
            Integer_Log.Flash_Log.Change_Parameter_Value
              (Log, Integer_Log.PARAM_2, 32 + J);

            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next /= No_Action);
            IO.Do_IO (Next);
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next = No_Action);
         end loop;
         --  Update PARAM_2 to 33, 34, 35

         for J in 1 .. 100 loop
            Integer_Log.Flash_Log.Increment_Parameter_Value
              (Log, Integer_Log.PARAM_1, Full);

            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next /= No_Action);
            IO.Do_IO (Next);
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next = No_Action);
         end loop;
         --  Update PARAM_1 to 102

         Assert (DB = [35, 102, 3]);

         IO.Close;
      end;

      declare
         DB   : Integer_Log.Integer_Array := Integer_Log.Initial;
         Log  : Integer_Log.Flash_Log.Flash_Log_State;
         Next : Integer_Log.Flash_Log.IO_Action := No_Action;

      begin
         IO.Open (Name);

         for J in 1 .. 32 loop
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            exit when Next = No_Action;
            IO.Do_IO (Next);
         end loop;

         Assert (Integer_Log.Flash_Log.Is_Ready (Log));
         Assert (Next = No_Action);
         --  Check that 32 actions are enough to get ready

         Assert (DB = [35, 102, 3]);
         --  Check value recovered from the log

         IO.Delete (Name);
      end;
   end Increments;

   ----------------------------
   -- Increments_And_Updates --
   ----------------------------

   procedure Increments_And_Updates (T : in out Trendy_Test.Operation'Class) is
      use type Integer_Log.Flash_Log.IO_Action;
      use type Integer_Log.Integer_Array;

      package IO is new File_IO (Integer_Log.Flash_Log);

      function No_Action return Integer_Log.Flash_Log.IO_Action is
        (Integer_Log.Flash_Log.No_Action);

      procedure Assert
        (Ok    : Boolean;
         Where : Trendy_Locations.Source_Location :=
           Trendy_Locations.Make_Source_Location) is
      begin
         Trendy_Test.Assertions.Assert (T, Ok, Where);
      end Assert;

      Name : constant String := "f04.dmp";

   begin
      T.Register;

      declare
         DB   : Integer_Log.Integer_Array := Integer_Log.Initial;
         Log  : Integer_Log.Flash_Log.Flash_Log_State;
         Next : Integer_Log.Flash_Log.IO_Action := No_Action;
         Full : Boolean;

      begin
         Integer_Log.Set_Parameter_Value (DB, Integer_Log.PARAM_1, 0);
         --  Implementation fails if the default is not zero!!!
         IO.Create (Name);

         for J in 1 .. 25 loop
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            exit when Next = No_Action;
            IO.Do_IO (Next);
         end loop;

         Assert (Integer_Log.Flash_Log.Is_Ready (Log));
         Assert (Next = No_Action);
         --  Check that 25 actions are enough to get ready

         Assert (DB = [9, 0, 3]);
         --  Check that emtpy log doesn't change parameters' default values

         for J in 1 .. 100 loop
            Integer_Log.Flash_Log.Increment_Parameter_Value
              (Log, Integer_Log.PARAM_1, Full);

            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next /= No_Action);
            IO.Do_IO (Next);
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next = No_Action);

            if Full then
               Integer_Log.Flash_Log.Change_Parameter_Value
                 (Log,
                  Integer_Log.PARAM_1,
                  Integer_Log.Get_Parameter_Value (DB, Integer_Log.PARAM_1));

               Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
               Assert (Next /= No_Action);
               IO.Do_IO (Next);
               Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
               Assert (Next = No_Action);
            end if;
         end loop;
         --  Update PARAM_1 to 100

         for J in 1 .. 3 loop
            Integer_Log.Flash_Log.Change_Parameter_Value
              (Log, Integer_Log.PARAM_2, 32 + J);

            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next /= No_Action);
            IO.Do_IO (Next);
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next = No_Action);
         end loop;
         --  Update PARAM_2 to 33, 34, 35

         Assert (DB = [35, 100, 3]);

         IO.Close;
      end;

      declare
         DB   : Integer_Log.Integer_Array := Integer_Log.Initial;
         Log  : Integer_Log.Flash_Log.Flash_Log_State;
         Next : Integer_Log.Flash_Log.IO_Action := No_Action;

      begin
         Integer_Log.Set_Parameter_Value (DB, Integer_Log.PARAM_1, 0);
         --  Implementation fails if the default is not zero!!!
         IO.Open (Name);

         for J in 1 .. 32 loop
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            exit when Next = No_Action;
            IO.Do_IO (Next);
         end loop;

         Assert (Integer_Log.Flash_Log.Is_Ready (Log));
         Assert (Next = No_Action);
         --  Check that 32 actions are enough to get ready

         Assert (DB = [35, 100, 3]);
         --  Check value recovered from the log

         IO.Delete (Name);
      end;
   end Increments_And_Updates;

   ---------------------
   -- Several_Updates --
   ---------------------

   procedure Several_Updates (T : in out Trendy_Test.Operation'Class) is
      use type Integer_Log.Flash_Log.IO_Action;
      use type Integer_Log.Integer_Array;

      package IO is new File_IO (Integer_Log.Flash_Log);

      function No_Action return Integer_Log.Flash_Log.IO_Action is
        (Integer_Log.Flash_Log.No_Action);

      procedure Assert
        (Ok    : Boolean;
         Where : Trendy_Locations.Source_Location :=
           Trendy_Locations.Make_Source_Location) is
      begin
         Trendy_Test.Assertions.Assert (T, Ok, Where);
      end Assert;

      Name : constant String := "f02.dmp";

   begin
      T.Register;

      declare
         DB   : Integer_Log.Integer_Array := Integer_Log.Initial;
         Log  : Integer_Log.Flash_Log.Flash_Log_State;
         Next : Integer_Log.Flash_Log.IO_Action := No_Action;

      begin
         IO.Create (Name);

         for J in 1 .. 25 loop
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            exit when Next = No_Action;
            IO.Do_IO (Next);
         end loop;

         Assert (Integer_Log.Flash_Log.Is_Ready (Log));
         Assert (Next = No_Action);
         --  Check that 25 actions are enough to get ready

         Assert (DB = [9, 2, 3]);
         --  Check that emtpy log doesn't change parameters' default values

         for J in 1 .. 3 loop
            Integer_Log.Flash_Log.Change_Parameter_Value
              (Log, Integer_Log.PARAM_1, 22 + J);

            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next /= No_Action);
            IO.Do_IO (Next);
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next = No_Action);
         end loop;
         --  Update PARAM_1 to 23, 24, 25

         for J in 1 .. 3 loop
            Integer_Log.Flash_Log.Change_Parameter_Value
              (Log, Integer_Log.PARAM_2, 32 + J);

            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next /= No_Action);
            IO.Do_IO (Next);
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next = No_Action);
         end loop;
         --  Update PARAM_2 to 33, 34, 35

         Integer_Log.Flash_Log.Change_Parameter_Value
           (Log, Integer_Log.PARAM_1, 26);
         --  Update PARAM_1 to 26

         Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
         Assert (Next /= No_Action);
         IO.Do_IO (Next);
         Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
         Assert (Next = No_Action);

         Assert (DB = [35, 26, 3]);

         IO.Close;
      end;

      declare
         DB   : Integer_Log.Integer_Array := Integer_Log.Initial;
         Log  : Integer_Log.Flash_Log.Flash_Log_State;
         Next : Integer_Log.Flash_Log.IO_Action := No_Action;

      begin
         IO.Open (Name);

         for J in 1 .. 32 loop
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            exit when Next = No_Action;
            IO.Do_IO (Next);
         end loop;

         Assert (Integer_Log.Flash_Log.Is_Ready (Log));
         Assert (Next = No_Action);
         --  Check that 32 actions are enough to get ready

         Assert (DB = [35, 26, 3]);
         --  Check value recovered from the log

         IO.Delete (Name);
      end;
   end Several_Updates;

   -------------------
   -- Single_Update --
   -------------------

   procedure Single_Update (T : in out Trendy_Test.Operation'Class) is

      use type Integer_Log.Flash_Log.IO_Action;
      use type Integer_Log.Integer_Array;

      package IO is new File_IO (Integer_Log.Flash_Log);

      function No_Action return Integer_Log.Flash_Log.IO_Action is
        (Integer_Log.Flash_Log.No_Action);

      procedure Assert
        (Ok    : Boolean;
         Where : Trendy_Locations.Source_Location :=
           Trendy_Locations.Make_Source_Location) is
      begin
         Trendy_Test.Assertions.Assert (T, Ok, Where);
      end Assert;

      Name : constant String := "f01.dmp";

   begin
      T.Register;

      declare
         DB   : Integer_Log.Integer_Array := Integer_Log.Initial;
         Log  : Integer_Log.Flash_Log.Flash_Log_State;
         Next : Integer_Log.Flash_Log.IO_Action := No_Action;

      begin
         IO.Create (Name);

         for J in 1 .. 25 loop
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            exit when Next = No_Action;
            IO.Do_IO (Next);
         end loop;

         Assert (Integer_Log.Flash_Log.Is_Ready (Log));
         Assert (Next = No_Action);
         --  Check that 25 actions are enough to get ready

         Assert (DB = [9, 2, 3]);
         --  Check that emtpy log doesn't change parameters' default values

         Integer_Log.Flash_Log.Change_Parameter_Value
           (Log, Integer_Log.PARAM_1, 22);
         --  Update PARAM_1 to `22`

         Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
         Assert (Next /= No_Action);
         IO.Do_IO (Next);
         Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
         Assert (Next = No_Action);

         Assert (DB = [9, 22, 3]);

         IO.Close;
      end;

      declare
         DB   : Integer_Log.Integer_Array := Integer_Log.Initial;
         Log  : Integer_Log.Flash_Log.Flash_Log_State;
         Next : Integer_Log.Flash_Log.IO_Action := No_Action;

      begin
         IO.Open (Name);

         for J in 1 .. 25 loop
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            exit when Next = No_Action;
            IO.Do_IO (Next);
         end loop;

         Assert (Integer_Log.Flash_Log.Is_Ready (Log));
         Assert (Next = No_Action);
         --  Check that 25 actions are enough to get ready

         Assert (DB = [9, 22, 3]);
         --  Check value recovered from the log

         IO.Delete (Name);
      end;
   end Single_Update;

   package Integer_Log_V2 is

      type Parameter_Kind is
        (PARAM_3,
         PARAM_2,
         PARAM_4,
         PARAM_1);

      procedure To_Parameter_Kind
        (Value   : String;
         Kind    : out Parameter_Kind;
         Success : out Boolean);

      procedure To_Parameter_Name
        (Value : out String;
         Kind  : Parameter_Kind);

      type Integer_Array is array (Parameter_Kind) of Integer;

      function Get_Parameter_Value
        (DB : Integer_Array; Kind : Parameter_Kind) return Integer is
           (DB (Kind));

      procedure Set_Parameter_Value
        (DB    : in out Integer_Array;
         Kind  : Parameter_Kind;
         Value : Integer);

      function File_Exists
        (Dummy  : Integer_Array;
         Ignore : Parameter_Kind) return Boolean is
           (raise Program_Error with "No files in the parameter database");

      procedure Set_File_Metadata
        (DB     : in out Integer_Array;
         Kind   : Parameter_Kind;
         Offset : Interfaces.Unsigned_32;
         Length : Interfaces.Unsigned_16) is null;

      package Flash_Log is new Config_FS.Flash_Log
        (CRC_Context        => Test_X25CRC.Checksum,
         Reset              => Reset_CRC,
         Update             => Test_X25CRC.Update,
         Value              => CRC_Value,
         Parameter_Value    => Integer,
         To_Parameter_Value => "+",
         Parameter_Kind     => Parameter_Kind,
         Database           => Integer_Array,
         First_Bitmask      => PARAM_1,
         Last_Bitmask       => PARAM_1);

      subtype Parameter_Name is Test_Parameters.Parameter_Name;

      function Z
        (Length : Positive) return String renames Test_Parameters.Z;

      type Parameter_Name_Map is array (Parameter_Kind) of Parameter_Name;

      Parameter_Names : constant Parameter_Name_Map :=
        [PARAM_1 => "PARAM_1" & Z (9),
         PARAM_2 => "PARAM_2" & Z (9),
         PARAM_3 => "PARAM_3" & Z (9),
         PARAM_4 => "PARAM_4" & Z (9)];

      package Naming is new Test_Parameters.Generic_Parameters
        (Parameter_Kind, Parameter_Name_Map, Parameter_Names);

      Initial : constant Integer_Array :=
        [PARAM_1 => 2, PARAM_2 => 9, PARAM_3 => 3, PARAM_4 => 4];

   end Integer_Log_V2;

   package body Integer_Log_V2 is

      procedure Set_Parameter_Value
        (DB    : in out Integer_Array;
         Kind  : Parameter_Kind;
         Value : Integer) is
      begin
         DB (Kind) := Value;
      end Set_Parameter_Value;

      procedure To_Parameter_Kind
        (Value   : String;
         Kind    : out Parameter_Kind;
         Success : out Boolean) is
      begin
         Naming.To_Parameter_Kind (Value, Kind, Success);
      end To_Parameter_Kind;

      procedure To_Parameter_Name
        (Value : out String;
         Kind  : Parameter_Kind) is
      begin
         Value := Naming.To_String (Kind);
      end To_Parameter_Name;

   end Integer_Log_V2;

   -------------
   -- Upgrade --
   -------------

   procedure Upgrade (T : in out Trendy_Test.Operation'Class) is
      procedure Assert
        (Ok    : Boolean;
         Where : Trendy_Locations.Source_Location :=
           Trendy_Locations.Make_Source_Location) is
      begin
         Trendy_Test.Assertions.Assert (T, Ok, Where);
      end Assert;

      Name : constant String := "f05.dmp";

   begin
      T.Register;

      declare
         use type Integer_Log.Flash_Log.IO_Action;
         use type Integer_Log.Integer_Array;

         package IO is new File_IO (Integer_Log.Flash_Log);

         function No_Action return Integer_Log.Flash_Log.IO_Action is
           (Integer_Log.Flash_Log.No_Action);

         DB   : Integer_Log.Integer_Array := Integer_Log.Initial;
         Log  : Integer_Log.Flash_Log.Flash_Log_State;
         Next : Integer_Log.Flash_Log.IO_Action := No_Action;
         Full : Boolean;

      begin
         Integer_Log.Set_Parameter_Value (DB, Integer_Log.PARAM_1, 0);
         --  Implementation fails if the default is not zero!!!
         IO.Create (Name);

         for J in 1 .. 25 loop
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            exit when Next = No_Action;
            IO.Do_IO (Next);
         end loop;

         Assert (Integer_Log.Flash_Log.Is_Ready (Log));
         Assert (Next = No_Action);
         --  Check that 25 actions are enough to get ready

         Assert (DB = [9, 0, 3]);
         --  Check that emtpy log doesn't change parameters' default values

         for J in 1 .. 100 loop
            Integer_Log.Flash_Log.Increment_Parameter_Value
              (Log, Integer_Log.PARAM_1, Full);

            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next /= No_Action);
            IO.Do_IO (Next);
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next = No_Action);

            if Full then
               Integer_Log.Flash_Log.Change_Parameter_Value
                 (Log,
                  Integer_Log.PARAM_1,
                  Integer_Log.Get_Parameter_Value (DB, Integer_Log.PARAM_1));

               Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
               Assert (Next /= No_Action);
               IO.Do_IO (Next);
               Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
               Assert (Next = No_Action);
            end if;
         end loop;
         --  Update PARAM_1 to 102

         for J in 1 .. 3 loop
            Integer_Log.Flash_Log.Change_Parameter_Value
              (Log, Integer_Log.PARAM_2, 32 + J);

            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next /= No_Action);
            IO.Do_IO (Next);
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next = No_Action);
         end loop;
         --  Update PARAM_2 to 33, 34, 35

         Assert (DB = [35, 100, 3]);

         IO.Close;
      end;

      declare
         use type Integer_Log_V2.Flash_Log.IO_Action;
         use type Integer_Log_V2.Integer_Array;
         use all type Integer_Log_V2.Parameter_Kind;

         package IO is new File_IO (Integer_Log_V2.Flash_Log);

         function No_Action return Integer_Log_V2.Flash_Log.IO_Action is
           (Integer_Log_V2.Flash_Log.No_Action);

         DB   : Integer_Log_V2.Integer_Array := Integer_Log_V2.Initial;
         Log  : Integer_Log_V2.Flash_Log.Flash_Log_State;
         Next : Integer_Log_V2.Flash_Log.IO_Action;
         Full : Boolean;

      begin
         Integer_Log_V2.Set_Parameter_Value (DB, Integer_Log_V2.PARAM_1, 0);
         --  Implementation fails if the default is not zero!!!
         IO.Open (Name);

         for J in 1 .. 32 loop
            Integer_Log_V2.Flash_Log.Process_IO (Log, Next, DB);
            exit when Next = No_Action;
            IO.Do_IO (Next);
         end loop;

         Assert (Integer_Log_V2.Flash_Log.Is_Ready (Log));
         Assert (Next = No_Action);
         --  Check that 32 actions are enough to get ready

         Assert
           (DB = [PARAM_1 => 100, PARAM_2 => 35, PARAM_3 => 3, PARAM_4 => 4]);
         --  Check value recovered from the log

         for P in Integer_Log_V2.Parameter_Kind loop
            if P = PARAM_1 then
               Integer_Log_V2.Flash_Log.Increment_Parameter_Value
                 (Log, P, Full);

               Assert (not Full);
            else
               Integer_Log_V2.Flash_Log.Change_Parameter_Value
                 (Log, P, Integer_Log_V2.Get_Parameter_Value (DB, P) + 1);
               --  Update PARAM_X to the next value
            end if;

            Integer_Log_V2.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next /= No_Action);
            IO.Do_IO (Next);
            Integer_Log_V2.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next = No_Action);
         end loop;

         IO.Close;
      end;

      declare
         use type Integer_Log_V2.Flash_Log.IO_Action;
         use type Integer_Log_V2.Integer_Array;
         use all type Integer_Log_V2.Parameter_Kind;

         package IO is new File_IO (Integer_Log_V2.Flash_Log);

         function No_Action return Integer_Log_V2.Flash_Log.IO_Action is
           (Integer_Log_V2.Flash_Log.No_Action);

         DB   : Integer_Log_V2.Integer_Array := Integer_Log_V2.Initial;
         Log  : Integer_Log_V2.Flash_Log.Flash_Log_State;
         Next : Integer_Log_V2.Flash_Log.IO_Action;

      begin
         Integer_Log_V2.Set_Parameter_Value (DB, Integer_Log_V2.PARAM_1, 0);
         --  Implementation fails if the default is not zero!!!
         IO.Open (Name);

         for J in 1 .. 32 loop
            Integer_Log_V2.Flash_Log.Process_IO (Log, Next, DB);
            exit when Next = No_Action;
            IO.Do_IO (Next);
         end loop;

         Assert (Integer_Log_V2.Flash_Log.Is_Ready (Log));
         Assert (Next = No_Action);
         --  Check that 32 actions are enough to get ready

         Assert
           (DB =
              [PARAM_1 => 101, PARAM_2 => 36, PARAM_3 => 4, PARAM_4 => 5]);
         --  Check value recovered from the log

         IO.Delete (Name);
      end;
   end Upgrade;

   -------------------------
   -- Wrong_Bitmask_Value --
   -------------------------

   procedure Wrong_Bitmask_Value (T : in out Trendy_Test.Operation'Class) is

      --  This test for a bug in Bitmask read log code. If we have records
      --
      --  <set kind=PARAM_1 value=0>
      --  <bitmask kind=PARAM_1 count="MAX_COUNT">
      --  <bitmask kind=PARAM_1 count="a few">
      --
      --  then log read ignores bitmask record after reading MAX_COUNT record
      --

      use type Integer_Log.Flash_Log.IO_Action;
      use type Integer_Log.Integer_Array;

      package IO is new File_IO (Integer_Log.Flash_Log);

      function No_Action return Integer_Log.Flash_Log.IO_Action is
        (Integer_Log.Flash_Log.No_Action);

      procedure Assert
        (Ok    : Boolean;
         Where : Trendy_Locations.Source_Location :=
           Trendy_Locations.Make_Source_Location) is
      begin
         Trendy_Test.Assertions.Assert (T, Ok, Where);
      end Assert;

      Name : constant String := "f06.dmp";

   begin
      T.Register;

      declare
         DB   : Integer_Log.Integer_Array := Integer_Log.Initial;
         Log  : Integer_Log.Flash_Log.Flash_Log_State;
         Next : Integer_Log.Flash_Log.IO_Action := No_Action;
         Full : Boolean;

      begin
         Integer_Log.Set_Parameter_Value (DB, Integer_Log.PARAM_1, 0);
         --  Implementation fails if the default is not zero!!!

         IO.Create (Name);

         for J in 1 .. 25 loop
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            exit when Next = No_Action;
            IO.Do_IO (Next);
         end loop;

         Assert (Integer_Log.Flash_Log.Is_Ready (Log));
         Assert (Next = No_Action);
         --  Check that 25 actions are enough to get ready

         Assert (DB = [9, 0, 3]);
         --  Check that emtpy log doesn't change parameters' default values

         begin
            Integer_Log.Flash_Log.Change_Parameter_Value
              (Log, Integer_Log.PARAM_1, 1);
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next /= No_Action);
            IO.Do_IO (Next);
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next = No_Action);
         end;
         --  Update PARAM_1 to 1

         for J in 1 .. 56 loop
            Integer_Log.Flash_Log.Increment_Parameter_Value
              (Log, Integer_Log.PARAM_1, Full);

            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next /= No_Action);
            IO.Do_IO (Next);
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next = No_Action);
         end loop;
         --  Update PARAM_1 to 57

         begin
            Integer_Log.Flash_Log.Increment_Parameter_Value
              (Log, Integer_Log.PARAM_1, Full);

            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next /= No_Action);
            IO.Do_IO (Next);
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            Assert (Next = No_Action);
         end;
         --  Update PARAM_1 to 58

         Assert (DB = [9, 58, 3]);

         IO.Close;
      end;

      declare
         DB   : Integer_Log.Integer_Array := Integer_Log.Initial;
         Log  : Integer_Log.Flash_Log.Flash_Log_State;
         Next : Integer_Log.Flash_Log.IO_Action := No_Action;

      begin
         Integer_Log.Set_Parameter_Value (DB, Integer_Log.PARAM_1, 0);
         --  Implementation fails if the default is not zero!!!
         IO.Open (Name);

         for J in 1 .. 32 loop
            Integer_Log.Flash_Log.Process_IO (Log, Next, DB);
            exit when Next = No_Action;
            IO.Do_IO (Next);
         end loop;

         Assert (Integer_Log.Flash_Log.Is_Ready (Log));
         Assert (Next = No_Action);
         --  Check that 32 actions are enough to get ready

         Assert (DB = [9, 58, 3]);
         --  Check value recovered from the log

         IO.Delete (Name);
      end;
   end Wrong_Bitmask_Value;

   procedure Journal_Bounds (T : in out Trendy_Test.Operation'Class) is
      use Integer_Log;
      package Journal renames Integer_Log.Flash_Log;
      use type Journal.IO_Action;
      use type Journal.IO_Action_Kind;
      use type Journal.Operation_Result;
      use type Interfaces.Unsigned_32;

      package IO is new File_IO (Journal);
      DB : Integer_Array := Initial;
      Next : Journal.IO_Action := Journal.No_Action;
      Capacity : constant := (128 * 1024 - 4096) / 8 - 1;

      procedure Drain (Log : in out Journal.Flash_Log_State) is
      begin
         for J in 1 .. 100 loop
            Journal.Process_IO (Log, Next, DB);
            exit when Next = Journal.No_Action;
            IO.Do_IO (Next);
         end loop;

         Trendy_Test.Assertions.Assert (T, Next = Journal.No_Action);
         Trendy_Test.Assertions.Assert (T, Journal.Is_Ready (Log));
      end Drain;
   begin
      T.Register;
      IO.Create ("bounds.dmp");

      declare
         Log : Journal.Flash_Log_State;
      begin
         Drain (Log);

         for J in 1 .. Capacity loop
            Journal.Change_Parameter_Value (Log, PARAM_2, J);
            Journal.Process_IO (Log, Next, DB);
            Trendy_Test.Assertions.Assert
              (T, Next.Kind = Journal.Write and then Next.Size = 8);
            Trendy_Test.Assertions.Assert
              (T, Next.Offset = 128 * 1024 - 8 *
                 Interfaces.Unsigned_32 (J));
            IO.Do_IO (Next);
            Drain (Log);
         end loop;

         Journal.Change_Parameter_Value (Log, PARAM_2, -1);
         Drain (Log);
         Trendy_Test.Assertions.Assert
           (T, Journal.Last_Result (Log) = Journal.No_Space);
         Trendy_Test.Assertions.Assert (T, DB (PARAM_2) = Capacity);
      end;

      --  Turn the newest record into a tombstone. The preceding value must
      --  be recovered and the tombstone must still consume its slot.
      Next := (Journal.Write, 8, 4104, [others => 0]);
      IO.Do_IO (Next);
      Next := Journal.No_Action;
      IO.Close;
      IO.Open ("bounds.dmp");
      DB := Initial;

      declare
         Log : Journal.Flash_Log_State;
      begin
         Drain (Log);
         Trendy_Test.Assertions.Assert (T, DB (PARAM_2) = Capacity - 1);
         Journal.Change_Parameter_Value (Log, PARAM_2, -1);
         Drain (Log);
         Trendy_Test.Assertions.Assert
           (T, Journal.Last_Result (Log) = Journal.No_Space);
         Trendy_Test.Assertions.Assert (T, DB (PARAM_2) = Capacity - 1);
      end;

      IO.Delete ("bounds.dmp");
   end Journal_Bounds;

   procedure File_Writes (T : in out Trendy_Test.Operation'Class) is
      use Integer_Log;

      type File_Metadata is record
         Exists : Boolean := False;
         Offset : Interfaces.Unsigned_32 := 0;
         Length : Interfaces.Unsigned_16 range 0 .. 65_534 := 0;
      end record;

      type File_Database is record
         Parameters : Integer_Array := Initial;
         File       : File_Metadata;
         Published  : Natural := 0;
      end record;

      function Get_Parameter_Value
        (DB : File_Database; Kind : Parameter_Kind) return Integer is
           (Integer_Log.Get_Parameter_Value (DB.Parameters, Kind));

      procedure Set_Parameter_Value
        (DB    : in out File_Database;
         Kind  : Parameter_Kind;
         Value : Integer) is
      begin
         Integer_Log.Set_Parameter_Value (DB.Parameters, Kind, Value);
      end Set_Parameter_Value;

      function Get_File_Metadata
        (DB   : File_Database;
         Kind : Parameter_Kind) return File_Metadata is
      begin
         pragma Assert (Kind = PARAM_TO_DELETE);
         return DB.File;
      end Get_File_Metadata;

      function File_Exists
        (DB     : File_Database;
         Ignore : Parameter_Kind) return Boolean is
           (DB.File.Exists);

      procedure Set_File_Metadata
        (DB   : in out File_Database;
         Kind : Parameter_Kind;
         Offset : Interfaces.Unsigned_32;
         Length : Interfaces.Unsigned_16) is
      begin
         pragma Assert (Kind = PARAM_TO_DELETE);
         DB.File := (True, Offset, Length);
         DB.Published := DB.Published + 1;
      end Set_File_Metadata;

      package Journal is new Config_FS.Flash_Log
        (CRC_Context        => Test_X25CRC.Checksum,
         Reset              => Reset_CRC,
         Update             => Test_X25CRC.Update,
         Value              => CRC_Value,
         Parameter_Value    => Integer,
         To_Parameter_Value => "+",
         Parameter_Kind     => Parameter_Kind,
         To_Parameter_Kind  => To_Parameter_Kind,
         To_Parameter_Name  => To_Parameter_Name,
         Database           => File_Database,
         File_Exists        => File_Exists,
         Set_File_Metadata  => Set_File_Metadata,
         Get_Parameter_Value => Get_Parameter_Value,
         Set_Parameter_Value => Set_Parameter_Value,
         First_Bitmask      => PARAM_1,
         Last_Bitmask       => PARAM_1,
         First_File         => PARAM_TO_DELETE,
         Last_File          => PARAM_TO_DELETE);
      use type Journal.IO_Action;
      use type Journal.Operation_Result;
      use type Interfaces.Unsigned_32;
      use type Interfaces.Unsigned_16;
      package IO is new File_IO (Journal);
      DB : File_Database;
      State : Journal.Flash_Log_State;
      Next : Journal.IO_Action := Journal.No_Action;
      Ctx : Test_X25CRC.Checksum;
      Checksum : Interfaces.Unsigned_16;
      Record_Bytes : Journal.Byte_Array (1 .. 8) :=
        [0, 253, 0, 2, 1, 2, 255, 255];

      procedure Assert (Ok : Boolean) is
      begin
         Trendy_Test.Assertions.Assert (T, Ok);
      end Assert;

      procedure Expect
        (Offset : Interfaces.Unsigned_32; Data : Journal.Byte_Array) is
      begin
         Journal.Process_IO (State, Next, DB);
         Assert (Next = Journal.IO_Action'
           (Journal.Write, Data'Length, Offset, Data));
         IO.Do_IO (Next);
      end Expect;

      procedure Done is
      begin
         Journal.Process_IO (State, Next, DB);
         Assert (Next = Journal.No_Action);
         Assert (Journal.Is_Ready (State));
      end Done;
   begin
      T.Register;
      IO.Create ("file_writes.dmp");
      for J in 1 .. 32 loop
         Journal.Process_IO (State, Next, DB);
         exit when Next = Journal.No_Action;
         IO.Do_IO (Next);
      end loop;
      Assert (Journal.Is_Ready (State));
      Assert (Get_File_Metadata (DB, PARAM_TO_DELETE) =
        File_Metadata'(False, 0, 0));

      Reset_CRC (Ctx);
      for Item of Record_Bytes loop
         Test_X25CRC.Update (Ctx, Item);
      end loop;
      Record_Bytes (1) := Journal.Byte (CRC_Value (Ctx) mod 256);
      Journal.Open_File (State, PARAM_TO_DELETE);
      Assert (not Journal.Is_Ready (State));
      Expect (131064, Record_Bytes);
      Expect (4096, [255, 255, 255, 255, 255, 255, 255, 127]);
      Done;
      Assert (Journal.File_Is_Open (State));
      Assert (not Get_File_Metadata (DB, PARAM_TO_DELETE).Exists);
      Done;
      Journal.Write_File (State, [1, 2, 3]);
      Done;
      Journal.Change_Parameter_Value (State, PARAM_2, 42);
      Journal.Process_IO (State, Next, DB);
      Assert (Next.Offset = 131056);
      IO.Do_IO (Next);
      Done;
      Assert (DB.Parameters (PARAM_2) = 42);
      Journal.Write_File (State, [4, 5, 6, 7, 8, 9]);
      Expect (4104, [1, 2, 3, 4, 5, 6, 7, 8]);
      Done;
      Reset_CRC (Ctx);
      for J in 1 .. 9 loop
         Test_X25CRC.Update (Ctx, Journal.Byte (J));
      end loop;
      Test_X25CRC.Update (Ctx, 9);
      Test_X25CRC.Update (Ctx, 0);
      Checksum := CRC_Value (Ctx);
      Journal.Close_File (State);
      Expect (4112, [9, 255, 255, 255, 255, 255, 255, 255]);
      Expect (4096, [9, 0, Journal.Byte (Checksum mod 256),
        Journal.Byte (Interfaces.Shift_Right (Checksum, 8))]);
      Expect (4100, [255, 255, 255, 63]);
      Assert (Journal.File_Is_Open (State));
      Assert (DB.Published = 0);
      Assert (not DB.File.Exists);
      Done;
      Assert (DB.Published = 1);
      Assert (not Journal.File_Is_Open (State));
      Assert (Get_File_Metadata (DB, PARAM_TO_DELETE) =
        File_Metadata'(True, 4104, 9));

      --  Replace with an empty file: predecessor flag is set, Changed stays 2.
      Record_Bytes := [0, 255, 3, 2, 2, 2, 255, 255];
      Reset_CRC (Ctx);
      for Item of Record_Bytes loop
         Test_X25CRC.Update (Ctx, Item);
      end loop;
      Record_Bytes (1) := Journal.Byte (CRC_Value (Ctx) mod 256);
      Journal.Open_File (State, PARAM_TO_DELETE);
      Expect (131048, Record_Bytes);
      Expect (4120, [255, 255, 255, 255, 255, 255, 255, 127]);
      Done;
      Assert (Get_File_Metadata (DB, PARAM_TO_DELETE) =
        File_Metadata'(True, 4104, 9));
      Reset_CRC (Ctx);
      Test_X25CRC.Update (Ctx, 0);
      Test_X25CRC.Update (Ctx, 0);
      Checksum := CRC_Value (Ctx);
      Journal.Close_File (State);
      Expect (4120, [0, 0, Journal.Byte (Checksum mod 256),
        Journal.Byte (Interfaces.Shift_Right (Checksum, 8))]);
      Expect (4124, [255, 255, 255, 63]);
      Assert (DB.Published = 1);
      Assert (DB.File = File_Metadata'(True, 4104, 9));
      Done;
      Assert (DB.Published = 2);
      Assert (Get_File_Metadata (DB, PARAM_TO_DELETE) =
        File_Metadata'(True, 4128, 0));

      --  The largest file fits, while the next byte must be rejected.
      Record_Bytes := [0, 255, 4, 2, 2, 2, 255, 255];
      Reset_CRC (Ctx);
      for Item of Record_Bytes loop
         Test_X25CRC.Update (Ctx, Item);
      end loop;
      Record_Bytes (1) := Journal.Byte (CRC_Value (Ctx) mod 256);
      Journal.Open_File (State, PARAM_TO_DELETE);
      Expect (131040, Record_Bytes);
      Expect (4128, [255, 255, 255, 255, 255, 255, 255, 127]);
      Done;
      Reset_CRC (Ctx);
      for J in 0 .. 4094 loop
         Journal.Write_File (State, [1 .. 16 => 42]);
         Expect (4136 + Interfaces.Unsigned_32 (J * 16), [1 .. 8 => 42]);
         Expect (4144 + Interfaces.Unsigned_32 (J * 16), [1 .. 8 => 42]);
         Done;
      end loop;
      Journal.Write_File (State, [1 .. 14 => 42]);
      Expect (69656, [1 .. 8 => 42]);
      Done;
      Assert (Journal.File_Space_Left (State) = 0);
      for J in 1 .. 65_534 loop
         Test_X25CRC.Update (Ctx, 42);
      end loop;
      Test_X25CRC.Update (Ctx, 254);
      Test_X25CRC.Update (Ctx, 255);
      Checksum := CRC_Value (Ctx);
      Journal.Close_File (State);
      Expect (69664, [42, 42, 42, 42, 42, 42, 255, 255]);
      Expect (4128, [254, 255, Journal.Byte (Checksum mod 256),
        Journal.Byte (Interfaces.Shift_Right (Checksum, 8))]);
      Expect (4132, [255, 255, 255, 63]);
      Assert (DB.Published = 2);
      Assert (DB.File = File_Metadata'(True, 4128, 0));
      Done;
      Assert (DB.Published = 3);
      Assert (Get_File_Metadata (DB, PARAM_TO_DELETE) =
        File_Metadata'(True, 4136, 65_534));

      --  Reserve a partial data block, then consume remaining space with
      --  parameter records. A rejected append must not prevent Close.
      Journal.Open_File (State, PARAM_TO_DELETE);
      for J in 1 .. 3 loop
         Journal.Process_IO (State, Next, DB);
         exit when Next = Journal.No_Action;
         IO.Do_IO (Next);
      end loop;
      Assert (Journal.Is_Ready (State));
      Journal.Write_File (State, [1, 2, 3]);
      Done;
      for J in 1 .. 20_000 loop
         Journal.Change_Parameter_Value (State, PARAM_2, J);
         Journal.Process_IO (State, Next, DB);
         exit when Journal.Last_Result (State) = Journal.No_Space;
         IO.Do_IO (Next);
         Done;
      end loop;
      Assert (Journal.Last_Result (State) = Journal.No_Space);
      Assert (Journal.File_Space_Left (State) < 16);
      --  Only the rest of the reserved block (5 bytes) is still available
      Assert (Journal.File_Space_Left (State) = 5);
      Assert (DB.Published = 3);
      Assert (DB.File = File_Metadata'(True, 4136, 65_534));
      Journal.Close_File (State);
      for J in 1 .. 5 loop
         Journal.Process_IO (State, Next, DB);
         exit when Next = Journal.No_Action;
         IO.Do_IO (Next);
      end loop;
      Assert (Journal.Is_Ready (State));
      Assert (DB.Published = 4);
      Assert (Get_File_Metadata (DB, PARAM_TO_DELETE) =
        File_Metadata'(True, 69680, 3));
      Journal.Open_File (State, PARAM_TO_DELETE);
      Assert (Journal.Last_Result (State) = Journal.No_Space);
      Done;
      Assert (DB.Published = 4);
      Assert (DB.File = File_Metadata'(True, 69680, 3));
      IO.Close;
      IO.Open ("file_writes.dmp");
      Next := Journal.No_Action;
      declare
         Mounted : Journal.Flash_Log_State;
         Fresh   : File_Database;
         Steps   : Natural := 0;
      begin
         --  Remount: skip blobs, find the end of the log and replay it
         --  until all parameters and files are found.
         loop
            Journal.Process_IO (Mounted, Next, Fresh);
            exit when Next = Journal.No_Action;
            Assert (Next.Kind in Journal.Read);
            IO.Do_IO (Next);
            Steps := Steps + 1;
         end loop;
         Assert (Journal.Is_Ready (Mounted));
         Assert (Fresh.Parameters = DB.Parameters);
         Assert (Fresh.File = File_Metadata'(True, 69680, 3));
         Assert (Fresh.Published = 1);
         Assert (Steps < 20_000);
      end;
      IO.Delete ("file_writes.dmp");
   end File_Writes;

end Test_Journal;
