--  SPDX-FileCopyrightText: 2026 Max Reznik <reznikmm@gmail.com>
--
--  SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception

with Interfaces;

package Test_X25CRC is
   --  CRC-16/MCRF4XX (X.25 accumulate) as used by MAVLink

   type Checksum is record
      Repr : Boolean := True;
      Low  : Interfaces.Unsigned_8 := 16#FF#;
      High : Interfaces.Unsigned_8 := 16#FF#;
   end record;

   procedure Update (Ctx : in out Checksum; Item : Interfaces.Unsigned_8);

end Test_X25CRC;
