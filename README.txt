עדכון ענן (GitHub) - נרות ביומי + איסוף נרות 30 דקות
1. ב-repo: החלף fetch_data.py, sw.js, update.yml. הוסף fetch_intraday.py. החלף index.html רק אם לא ערכת אותו ידנית.
   update.yml נמצא בתיקייה .github/workflows/
2. Actions > Update data and publish scanner > Run workflow.
   הריצה הראשונה איטית (10-20 דקות): טוענת מחדש 5 שנות היסטוריה עם פתיחה/גבוה/נמוך.
3. בדיקה: פתח את data.js באתר, לכל שורה צריכים להיות 6 שדות. ובאתר: intraday_report.txt
4. בנייד: סגור ופתח את האפליקציה פעמיים (או נקה נתוני אתר) כדי לטעון את הגרסה החדשה.
