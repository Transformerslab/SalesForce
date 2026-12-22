# ไฟล์ Excel สมมติสำหรับทดสอบตัวนำเข้า (ข้อมูลปลอมทั้งหมด)
import sys, datetime
from openpyxl import Workbook
out = sys.argv[1]
wb = Workbook(); ws = wb.active; ws.title = 'Prospect 2027'
ws['A1'] = 'Prospect Pipeline ปี 2027 (ข้อมูลสมมติ)'
ws.append([]); ws.append(['Team','Month','Company','Products','Status','Sales','Eff. Date','Member','EST Premium','Comm %','Insurer-Quotations','% Probability','Remark/Action','Insurer'])
ws.append(['T5A',3,'E2E Alpha Co','Group EB','New Business','P5 Sale One',datetime.date(2027,3,10),20,150000,0.15,'MTL/AIA',0.5,'นัดประชุม',None])
ws.append(['T5A',4,'E2E Beta Co','IL','Renew Business','E2E New Seller',datetime.date(2027,4,1),5,50000,0.1,'Zeta Assurance',0.25,None,None])
ws.append(['T5B',None,'E2E Gamma Co','CO-OP','New Business','P5 Sale B','15/05/2027',0,0,0,None,1,None,'Zeta Assurance'])
ws.append(['T5A',None,'E2E Bad Co','XYZ','New Business','P5 Sale One',None,None,None,None,None,0,None,None])
b = wb.create_sheet('Budget 2032')
b.append(['Team','Product','Business Type','Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec','Annual'])
b.append(['T5A','Group EB','NB'] + [1000]*12 + [12000])
b.append([None,None,'RW'] + [500]*12 + [6500])
b.append(['Total',None,None] + [1500]*12 + [18500])
wb.save(out + '/e2e-import.xlsx')
open(out + '/broken.xlsx', 'w').write('not an excel file')
