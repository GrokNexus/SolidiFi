/* Monthly close: Actual. Generated test fixture, not a real application. */
SET UPDATECALC OFF;
SET AGGMISSG ON;
FIX ("Actual")
  FIX (@LEVMBRS("Entity", 0), @LEVMBRS("Period", 0))
    "Bonus_Accrual" = "Salaries" * 0.1;
  ENDFIX
  CALC DIM ("Account", "Entity");
  AGG ("Entity");
ENDFIX
/* translate local books to the reporting currency */
CCONV "Act_Rate"->"USD";
DATACOPY "Actual" TO "Forecast";
