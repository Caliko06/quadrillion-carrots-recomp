"""Contact sheet: sheet.py <out.png> <columns> <picture...>  (1000 px wide)"""
import sys
from PIL import Image
out,cols,files=sys.argv[1],int(sys.argv[2]),sys.argv[3:]
ims=[Image.open(f).convert('RGB') for f in files]; w=1000//cols; h=w*ims[0].height//ims[0].width
s=Image.new('RGB',(w*cols,h*-(-len(ims)//cols)))
for i,m in enumerate(ims): s.paste(m.resize((w,h),Image.LANCZOS),(i%cols*w,i//cols*h))
s.save(out)
