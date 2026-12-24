--  SPDX-FileCopyrightText: 2026 Max Reznik <reznikmm@gmail.com>
--
--  SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception

package body Test_X25CRC is

   use type Interfaces.Unsigned_8;
   use type Interfaces.Unsigned_16;

   ------------
   -- Update --
   ------------

   procedure Update (Ctx : in out Checksum; Item : Interfaces.Unsigned_8) is
      CRC : constant Interfaces.Unsigned_16 :=
        Interfaces.Unsigned_16 (Ctx.High) * 256
          + Interfaces.Unsigned_16 (Ctx.Low);
      Tmp : Interfaces.Unsigned_8 := Item xor Ctx.Low;
      Result : Interfaces.Unsigned_16;
   begin
      Tmp := Tmp xor Interfaces.Shift_Left (Tmp, 4);

      Result := Interfaces.Shift_Right (CRC, 8)
        xor Interfaces.Shift_Left (Interfaces.Unsigned_16 (Tmp), 8)
        xor Interfaces.Shift_Left (Interfaces.Unsigned_16 (Tmp), 3)
        xor Interfaces.Shift_Right (Interfaces.Unsigned_16 (Tmp), 4);

      Ctx.Low := Interfaces.Unsigned_8 (Result mod 256);
      Ctx.High := Interfaces.Unsigned_8 (Result / 256);
   end Update;

end Test_X25CRC;
