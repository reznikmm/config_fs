--  SPDX-FileCopyrightText: 2026 Max Reznik <reznikmm@gmail.com>
--
--  SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception

pragma SPARK_Mode;

package body Flash_Log_Instances is

   use type Interfaces.Unsigned_16;

   procedure Reset (Ctx : out CRC_Context) is
   begin
      Ctx := (Value => 16#FFFF#);
   end Reset;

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

   procedure To_Parameter_Name
     (Value : out String;
      Kind  : Parameter_Kind)
   is
      Image : constant String := Parameter_Kind'Image (Kind);
   begin
      Value := [others => ASCII.NUL];

      for J in Value'Range loop
         if J - Value'First < Image'Length then
            Value (J) := Image (Image'First + (J - Value'First));
         end if;
      end loop;
   end To_Parameter_Name;

   procedure Set_Parameter_Value
     (DB    : in out Database;
      Kind  : Parameter_Kind;
      Value : Interfaces.Unsigned_32) is
   begin
      DB.Values (Kind) := Value;
   end Set_Parameter_Value;

   procedure Set_File_Metadata
     (DB     : in out Database;
      Kind   : Parameter_Kind;
      Offset : Interfaces.Unsigned_32;
      Length : Interfaces.Unsigned_16) is
   begin
      DB.Offsets (Kind) := Offset;
      DB.Lengths (Kind) := Length;
   end Set_File_Metadata;

   procedure Set_Parameter_Value
     (DB    : in out Integer_Array;
      Kind  : Parameter_Kind;
      Value : Integer) is
   begin
      DB (Kind) := Value;
   end Set_Parameter_Value;

end Flash_Log_Instances;
