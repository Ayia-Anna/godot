"""Spatial/temporal sentinels shared by GPU captures and injected defects."""
from collections import deque
import numpy as np


def largest_blob(y, x, width):
    # 8-connected, sparse. Padding prevents row wrap.
    stride = width + 2
    todo = set((y*stride+x).tolist())
    largest = 0
    while todo:
        stack = [todo.pop()]
        size = 0
        while stack:
            i = stack.pop()
            size += 1
            for j in (i-stride-1,i-stride,i-stride+1,i-1,i+1,i+stride-1,i+stride,i+stride+1):
                if j in todo:
                    todo.remove(j)
                    stack.append(j)
        largest = max(largest, size)
    return largest


def window_peak(y, x, side):
    if len(y)==0:
        return 0
    # A maximum square can start at an occupied row and column. Use a
    # difference image cropped to the bounding box of this frame's events.
    y, x = y-y.min(), x-x.min()
    diff = np.zeros((y.max()+side+1, x.max()+side+1), np.int32)
    for dy,dx,sign in [(0,0,1),(side,side,1),(0,side,-1),(side,0,-1)]:
        np.add.at(diff,(y+dy,x+dx),sign)
    diff.cumsum(axis=0,out=diff)
    diff.cumsum(axis=1,out=diff)
    return int(diff.max())


def hotspots(a,mask):
    h,w = mask.shape
    previous = deque(maxlen=96)
    periods = {p:0 for p in (4,8,16,32)}
    hits = np.zeros((h,w),np.uint16)
    peak = {32:0,64:0}
    blob = 0
    series = []
    for i in range(1,len(a)-1):
        mid = a[i].astype(np.float32,copy=False)
        left,right = mid-a[i-1],mid-a[i+1]
        hot = mask & (((left>3)&(right>3))|((left< -3)&(right< -3)))
        hits += hot
        y,x = np.nonzero(hot)
        series.append(int(len(y)))
        if len(y):
            if len(y)>blob:
                blob = max(blob,largest_blob(y,x,w))
            for side in peak:
                if len(y)>peak[side]:
                    peak[side] = max(peak[side],window_peak(y,x,side))
        packed = np.packbits(hot)
        for p in periods:
            if len(previous)>=3*p and len(y)>periods[p]:
                repeated = packed & previous[-p] & previous[-2*p] & previous[-3*p]
                if repeated.any():
                    yy,xx = np.nonzero(np.unpackbits(repeated,count=h*w).reshape(h,w))
                    periods[p] = max(periods[p],window_peak(yy,xx,64))
        previous.append(packed)
    return dict(blob=blob,win32=peak[32],win64=peak[64],repeat_max=int(hits.max()),
                frame_counts=series,**{f"period{p}":v for p,v in periods.items()})


def repeat_failures(row):
    return [f"recurring {p}-frame flash" for p in (4,8,16,32) if row[f"period{p}"]>=12]


def paired_image(current, reference):
    a,b = [im.astype(np.float32)[:,:,:3] for im in (current,reference)]
    if a.shape!=b.shape:
        raise ValueError("Image size mismatch")
    errors=[]
    if abs(a.mean()-b.mean())>max(.8,.022*b.mean()):
        errors.append("brightness")
    def contrast(im):
        return sum(abs(np.diff(im,axis=d)).mean() for d in (0,1))
    if contrast(a)<contrast(b)*.84:
        errors.append("detail loss")
    if np.any(abs((a-b).mean((0,1)))>3):
        errors.append("color")
    return errors


def transition_error(current,reference):
    # Peak local RGB drift over time, including short-lived loss and stale tails.
    if current.shape!=reference.shape:
        raise ValueError("Different trajectories")
    d=current.astype(np.float32)-reference.astype(np.float32)
    return float(np.max(np.abs(d).mean(-1)))


def drift_curve(rgb):
    # Input: frame x tiles x RGB means.
    a=rgb.astype(np.float32)
    blocks=a[:len(a)//8*8].reshape(-1,8,*a.shape[1:]).mean(1)
    return float(np.ptp(blocks,axis=0).max())

def injected_checks(image):
    """Positive and negative controls made from a real, frozen receiver."""
    from PIL import Image, ImageFilter
    source = Image.fromarray(image).convert("RGB").resize((192,108))
    still = np.asarray(source, dtype=np.float32)
    blurred = np.asarray(source.filter(ImageFilter.GaussianBlur(2)))
    luma = np.asarray(source.convert("L"),dtype=np.float32)
    mask = np.ones_like(luma,dtype=bool)
    seq = np.repeat(luma[None],132,0)
    checks = dict(clean=not paired_image(still,still) and not repeat_failures(hotspots(seq,mask)),
                  dim="brightness" in paired_image(still*.97,still),
                  blurred="detail loss" in paired_image(blurred,still))
    for period in (4,8,16,32):
        a = seq.copy()
        a[3::period,30:34,62:66] += 8
        row = hotspots(a,mask)
        checks[f"period{period}"] = bool(repeat_failures(row) and row[f"period{period}"]==16
            and row["win32"]==row["win64"]==row["blob"]==16 and row["repeat_max"]>=4)
    tiles = still.reshape(9,12,16,12,3).mean((1,3))
    base = np.repeat(tiles[None],128,0)
    a = base.copy()
    a[55,2:7,8:14] = 0
    checks["mirror_drop"] = transition_error(a,base)>6
    a = base.copy()
    a[64:72,3,4,0] += 24
    checks["red_tail"] = transition_error(a,base)>6
    a = base.copy()
    a[:,0,0,2] += np.linspace(0,9,len(a))
    checks["corner_blue"] = drift_curve(a)>4
    a = base+4*np.sin(np.arange(len(base))*np.pi/32)[:,None,None,None]
    checks["breathing"] = drift_curve(a)>4
    return checks
