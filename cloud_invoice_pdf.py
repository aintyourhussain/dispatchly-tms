"""B5 draft PDF. Read-only; no issuance or payment side effects."""
from io import BytesIO
from uuid import UUID
from xml.sax.saxutils import escape

from fastapi import APIRouter, HTTPException, Request, Response

from cloud_invoice_read import read_invoice, NO_CACHE

router = APIRouter(prefix="/api/cloud", tags=["Cloud Invoice PDF"])


def usd(cents):
    return f"${cents // 100:,}.{cents % 100:02d}"


def rate(bps):
    return f"{bps // 100}.{bps % 100:02d}%"


def render_pdf(data):
    from reportlab.lib import colors
    from reportlab.lib.pagesizes import letter
    from reportlab.lib.styles import getSampleStyleSheet, ParagraphStyle
    from reportlab.platypus import SimpleDocTemplate, Paragraph, Spacer, Table, TableStyle, LongTable, KeepTogether

    NAVY = colors.HexColor("#143456")
    BLUE = colors.HexColor("#1768c7")
    PALE = colors.HexColor("#edf4fb")
    inv, lines = data["invoice"], data["lines"]
    status = inv["status"]
    draft = status == "draft"
    label = {"draft": "DRAFT INVOICE", "issued": "INVOICE", "paid": "PAID INVOICE", "void": "VOID INVOICE"}[status]
    notice = {"draft": "Not issued for payment.", "issued": "Issued dispatch service invoice.", "paid": "Payment recorded in full.", "void": "This invoice is void and not payable."}[status]
    out = BytesIO()
    doc = SimpleDocTemplate(out, pagesize=letter, leftMargin=42, rightMargin=42,
                            topMargin=46, bottomMargin=54, title=label)
    styles = getSampleStyleSheet()
    styles.add(ParagraphStyle(name="InvoiceBody", fontName="Helvetica", fontSize=9, leading=13, textColor=NAVY, splitLongWords=1))
    styles.add(ParagraphStyle(name="InvoiceHeading", fontName="Helvetica-Bold", fontSize=22, leading=26, textColor=NAVY))
    styles.add(ParagraphStyle(name="InvoiceSmall", fontName="Helvetica", fontSize=8, leading=11, textColor=NAVY))

    def p(value, style="InvoiceBody"):
        text = "".join(c if c.isprintable() else " " for c in str(value))
        return Paragraph(escape(text), styles[style])

    story = [p("DISPATCHLY TMS", "InvoiceSmall"), p(label, "InvoiceHeading"),
             p(notice, "InvoiceSmall"), Spacer(1, 14)]
    info = Table([[p("BILL FROM", "InvoiceSmall"), p("BILL TO", "InvoiceSmall")],
                  [p(data["agency_name"]), p(data["carrier_name"])],
                  [p("INVOICE STATUS" if draft else "INVOICE NUMBER", "InvoiceSmall"), p("BILLING PERIOD", "InvoiceSmall")],
                  [p("Draft" if draft else inv["invoice_number"]), p(f'{inv["period_start"]} to {inv["period_end"]}')]], colWidths=[264, 264])
    info.setStyle(TableStyle([("BACKGROUND", (0,0), (-1,-1), PALE), ("VALIGN", (0,0), (-1,-1), "TOP"),
                              ("LEFTPADDING", (0,0), (-1,-1), 10), ("BOTTOMPADDING", (0,0), (-1,-1), 8)]))
    story.extend([info, Spacer(1, 15)])
    if not draft:
        story.extend([p(f'Issue date: {inv["issued_date"]}'), Spacer(1, 6)])
    pricing = "Flat weekly fee" if inv["fee_type"] == "flat" else rate(inv["fee_bps"])
    story.extend([p(f"Gross revenue: {usd(inv['total_gross_cents'])}   |   Billing: {pricing}"), Spacer(1, 10)])
    cells = [["DESCRIPTION", "GROSS", "RATE", "FEE"]]
    for line in lines:
        cells.append([p(line["description"]), usd(line["gross_cents"]),
                      "Flat" if line["line_type"] == "weekly_flat" else rate(line["fee_bps"]), usd(line["fee_cents"])])
    table = LongTable(cells, colWidths=[236, 106, 80, 106], repeatRows=1, hAlign="LEFT")
    table.setStyle(TableStyle([("BACKGROUND", (0,0), (-1,0), NAVY), ("TEXTCOLOR", (0,0), (-1,0), colors.white),
        ("FONTNAME", (0,0), (-1,0), "Helvetica-Bold"), ("FONTSIZE", (0,0), (-1,-1), 9),
        ("ALIGN", (1,0), (-1,-1), "RIGHT"), ("VALIGN", (0,0), (-1,-1), "TOP"),
        ("ROWBACKGROUNDS", (0,1), (-1,-1), [colors.white, PALE]), ("BOTTOMPADDING", (0,0), (-1,-1), 8),
        ("TOPPADDING", (0,0), (-1,-1), 8)]))
    story.append(table)
    total = Table([["TOTAL DISPATCH FEE (USD)", usd(inv["fee_cents"])]], colWidths=[322,206])
    total.setStyle(TableStyle([("BACKGROUND", (0,0), (-1,-1), BLUE), ("TEXTCOLOR", (0,0), (-1,-1), colors.white),
        ("FONTNAME", (0,0), (-1,-1), "Helvetica-Bold"), ("ALIGN", (1,0), (1,0), "RIGHT"),
        ("TOPPADDING", (0,0), (-1,-1), 12), ("BOTTOMPADDING", (0,0), (-1,-1), 12)]))
    story.append(KeepTogether([Spacer(1, 14), total, Spacer(1, 10), p(notice, "InvoiceSmall")]))

    if not draft and inv.get("recorded_payment_cents") is not None and status != "void":
        paid = inv["recorded_payment_cents"]
        story.extend([Spacer(1, 8), p(f"Payments recorded: {usd(paid)} | Outstanding: {usd(inv['fee_cents']-paid)}")])

    def footer(canvas, doc):
        canvas.saveState()
        canvas.setStrokeColor(PALE)
        canvas.line(42, 40, 570, 40)
        canvas.setFont("Helvetica", 8)
        canvas.setFillColor(NAVY)
        canvas.drawString(42, 26, f"{status.upper()} | Dispatchly TMS | {notice}")
        canvas.drawRightString(570, 26, f"Page {doc.page}")
        canvas.restoreState()

    doc.build(story, onFirstPage=footer, onLaterPages=footer)
    return out.getvalue()


@router.get("/invoices/{invoice_id}/pdf")
async def invoice_pdf(invoice_id: UUID, request: Request):
    data = await read_invoice(request, invoice_id)
    try:
        # Keep rendering off the event loop.
        from starlette.concurrency import run_in_threadpool
        pdf = await run_in_threadpool(render_pdf, data)
    except Exception:
        raise HTTPException(503, "Invoice PDF generation failed") from None
    prefix = data["invoice"]["status"]
    return Response(pdf, media_type="application/pdf", headers={**NO_CACHE,
        "Content-Disposition": f'attachment; filename="{prefix}-{invoice_id}.pdf"'})
