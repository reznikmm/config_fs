--  SPDX-FileCopyrightText: 2026 Max Reznik <reznikmm@gmail.com>
--
--  SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception

with Test_Volumes;
with Test_Journal;
with Trendy_Test.Reports;

procedure Testsuite is
   Tests : constant Trendy_Test.Test_Group :=
     [Test_Volumes.Test_Format_Empty_Flash'Access,
      Test_Volumes.Test_Remount_Parameters'Access,
      Test_Volumes.Test_Remount_Bitmask'Access,
      Test_Volumes.Test_Remount_File'Access,
      Test_Volumes.Test_No_Space'Access,
      Test_Volumes.Test_Power_Loss'Access,
      Test_Journal.Journal_Bounds'Access,
      Test_Journal.File_Writes'Access,
      Test_Journal.Single_Update'Access,
      Test_Journal.Several_Updates'Access,
      Test_Journal.Increments'Access,
      Test_Journal.Increments_And_Updates'Access,
      Test_Journal.Upgrade'Access,
      Test_Journal.Wrong_Bitmask_Value'Access];
begin
   Trendy_Test.Register (Tests);
   Trendy_Test.Reports.Print_Basic_Report (Trendy_Test.Run);
end Testsuite;
