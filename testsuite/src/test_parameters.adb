--  SPDX-FileCopyrightText: 2026 Max Reznik <reznikmm@gmail.com>
--
--  SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception

package body Test_Parameters is

   ------------------------
   -- Generic_Parameters --
   ------------------------

   package body Generic_Parameters is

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
            if Parameter_Names (J) = Value then
               Kind := J;
               Success := True;
               return;
            end if;
         end loop;
      end To_Parameter_Kind;

   end Generic_Parameters;

end Test_Parameters;
